#!/usr/bin/env python3
"""Fail-closed fixtures for the signed Harmony standard release artifact."""

from __future__ import annotations

import base64
import copy
import hashlib
import json
import os
import re
import sys
import tempfile
import unittest
import warnings
import zipfile
from pathlib import Path
from unittest import mock

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT))
sys.path.insert(0, str(ROOT / "tools"))

from harmony_release_artifact import (  # noqa: E402
    HarmonyReleaseArtifactError,
    OfficialHapSignVerifier,
    inspect_harmony_release_artifact,
)
from harmony_release_archive import (  # noqa: E402
    CAPABILITY_INTENT_CODEC_CALLS,
    COMMON_MODULE_EVIDENCE,
    FORBIDDEN_CAPABILITY_INTENT_CODEC_TOKENS,
    HARMONY_AUTHENTICATED_RECORD_MARKER,
    HARMONY_PRODUCT_MARKER,
    HARMONY_RETIRED_PRODUCT_MARKERS,
    OfficialLlvmNmSymbolInspector,
    RECORD_NAPI_CALLS,
    REQUIRED_NATIVE_SYMBOLS,
    STANDARD_MODULE_EVIDENCE,
    _contains_token,
)
from release_compatibility_abi import (  # noqa: E402
    CAPABILITY_WIRE_CODEC_ABI_SYMBOLS,
    CORE_COMPATIBILITY_ABI_SYMBOLS,
)
from tools.tests.harmony_elf_fixture import elf64_aarch64  # noqa: E402

MODULE_CODEC_EVIDENCE = b"\0".join(
    (b"O" if b"Profile" in value else b"A") + value
    for value in CAPABILITY_INTENT_CODEC_CALLS
) + b"\0"
NATIVE_CODEC_EVIDENCE = b"\0" + b"\0".join(CAPABILITY_INTENT_CODEC_CALLS) + b"\0"
MODULE_RECORD_EVIDENCE = b"\0".join(b"A" + value for value in RECORD_NAPI_CALLS) + b"\0"
NATIVE_RECORD_EVIDENCE = b"\0" + b"\0".join(RECORD_NAPI_CALLS) + b"\0"


def der_item(tag: int, payload: bytes) -> bytes:
    if len(payload) >= 0x80:
        raise AssertionError("fixture DER payload unexpectedly large")
    return bytes((tag, len(payload))) + payload


def fixture_certificate(subject: str, issuer: str, serial: int) -> bytes:
    def name(value: str) -> bytes:
        return der_item(0x30, der_item(0x0C, value.encode("ascii")))

    tbs = der_item(
        0x30,
        der_item(0x02, bytes((serial,)))
        + der_item(0x30, b"")
        + name(issuer)
        + der_item(0x30, b"")
        + name(subject)
        + der_item(0x30, b""),
    )
    return der_item(0x30, tbs + der_item(0x30, b"") + der_item(0x03, b"\x00"))


class FakeVerifier:
    def __init__(self, accepted: bool = True, signer: str = "a" * 64) -> None:
        self.accepted = accepted
        self.signer = signer
        self.calls: list[Path] = []

    def verify(self, hap_path: Path) -> str:
        self.calls.append(hap_path)
        if not self.accepted:
            raise HarmonyReleaseArtifactError(
                "signature-invalid", "fixture verifier rejected HAP"
            )
        return self.signer


class FakeSymbolInspector:
    def __init__(self, symbols=None) -> None:
        self.expected = list(REQUIRED_NATIVE_SYMBOLS if symbols is None else symbols)

    def symbols(self, _library_path: Path):
        return list(self.expected)


class HarmonyReleaseArtifactTests(unittest.TestCase):
    def setUp(self) -> None:
        self.temporary = tempfile.TemporaryDirectory(prefix="sc-harmony-release-artifact-")
        self.root = Path(self.temporary.name)

    def tearDown(self) -> None:
        self.temporary.cleanup()

    @staticmethod
    def metadata() -> tuple[dict, dict, bytes]:
        pack_app = {
            "bundleName": "com.superconnect.pad",
            "bundleType": "app",
            "version": {"code": 1000003, "name": "1.0.0", "build": "1"},
        }
        module_app = {
            "bundleName": "com.superconnect.pad",
            "bundleType": "app",
            "versionCode": 1000003,
            "versionName": "1.0.0",
            "buildVersion": "1",
            "debug": False,
        }
        module_summary = {
            "deviceType": ["phone", "tablet"],
            "distro": {
                "moduleType": "entry",
                "installationFree": False,
                "deliveryWithInstall": True,
                "moduleName": "entry",
            },
        }
        pack = {
            "summary": {
                "app": copy.deepcopy(pack_app),
                "modules": [copy.deepcopy(module_summary)],
            },
            "packages": [
                {
                    "name": "entry-default",
                    "moduleType": "entry",
                    "deviceType": ["phone", "tablet"],
                    "deliveryWithInstall": True,
                }
            ],
        }
        module = {
            "app": copy.deepcopy(module_app),
            "module": {
                "name": "entry",
                "type": "entry",
                "deviceTypes": ["phone", "tablet"],
                "deliveryWithInstall": True,
            },
        }
        module_bytes = b"\0".join(
            (HARMONY_PRODUCT_MARKER, HARMONY_AUTHENTICATED_RECORD_MARKER)
            + COMMON_MODULE_EVIDENCE
            + STANDARD_MODULE_EVIDENCE
        ) + b"\0" + MODULE_CODEC_EVIDENCE + MODULE_RECORD_EVIDENCE
        return pack, module, module_bytes

    def write_hap(
        self,
        *,
        pack_mutator=None,
        module_mutator=None,
        module_bytes: bytes | None = None,
        native_bytes: bytes | None = None,
        name: str = "superconnect-standard-signed.hap",
    ) -> Path:
        pack, module, default_module_bytes = self.metadata()
        if pack_mutator is not None:
            pack_mutator(pack)
        if module_mutator is not None:
            module_mutator(module)
        path = self.root / name
        with zipfile.ZipFile(path, "w", compression=zipfile.ZIP_DEFLATED) as archive:
            archive.writestr("pack.info", json.dumps(pack))
            archive.writestr("module.json", json.dumps(module))
            archive.writestr(
                "ets/modules.abc",
                default_module_bytes if module_bytes is None else module_bytes,
            )
            archive.writestr(
                "libs/arm64-v8a/libsuperconnect.so",
                elf64_aarch64("libc.so") + NATIVE_CODEC_EVIDENCE + NATIVE_RECORD_EVIDENCE
                if native_bytes is None
                else native_bytes,
            )
        return path

    def write_app(self, *, package_name: str = "entry-default") -> Path:
        hap = self.write_hap(name="entry-default.hap")
        pack, _, _ = self.metadata()
        pack["packages"][0]["name"] = package_name
        app = self.root / "superconnect-standard.app"
        with zipfile.ZipFile(app, "w", compression=zipfile.ZIP_DEFLATED) as archive:
            archive.writestr("pack.info", json.dumps(pack))
            archive.write(hap, hap.name)
        return app

    def inspect(self, path: Path, verifier=None, symbols=None):
        return inspect_harmony_release_artifact(
            path, verifier or FakeVerifier(), FakeSymbolInspector(symbols)
        )

    def test_signed_hap_and_app_have_one_standard_identity(self) -> None:
        pack, module, _module_bytes = self.metadata()
        self.assertNotIn("debug", pack["summary"]["app"])
        self.assertFalse(module["app"]["debug"])
        hap = self.write_hap()
        identity = self.inspect(hap)
        self.assertEqual("com.superconnect.pad", identity["bundleId"])
        self.assertEqual("1.0.0", identity["version"])
        self.assertEqual("1", identity["build"])
        self.assertEqual("1000003", identity["versionCode"])
        self.assertEqual(
            ["authenticated-records", "tcp-receiver", "udp-receiver"],
            identity["capabilities"],
        )
        self.assertEqual(["sc_harmony_standard_composition_v1"], identity["productMarkers"])
        self.assertEqual(hashlib.sha256(hap.read_bytes()).hexdigest(), identity["sha256"])
        verifier = FakeVerifier()
        app = self.write_app()
        app_identity = self.inspect(app, verifier)
        self.assertEqual(identity["bundleId"], app_identity["bundleId"])
        self.assertEqual(1, len(verifier.calls))
        self.assertEqual(".hap", verifier.calls[0].suffix)
        self.assertNotEqual(app, verifier.calls[0])
        raw = (ROOT / "harmony" / "build-profile.json5").read_text(encoding="utf-8")
        document = json.loads(re.sub(r",\s*([}\]])", r"\1", re.sub(r"//[^\n]*", "", raw)))
        self.assertEqual(["default"], [item["name"] for item in document["app"]["products"]])
        self.assertEqual("com.superconnect.pad", document["app"]["products"][0]["bundleName"])

    def test_module_codec_product_and_capability_evidence_are_exact(self) -> None:
        module = self.metadata()[2]
        native = elf64_aarch64("libc.so") + NATIVE_CODEC_EVIDENCE + NATIVE_RECORD_EVIDENCE
        for location, good in (("module_bytes", module), ("native_bytes", native)):
            for token in CAPABILITY_INTENT_CODEC_CALLS + RECORD_NAPI_CALLS:
                for mutation, bad in (
                    ("missing", good.replace(token, b"", 1)),
                    ("suffix", good.replace(token, token + b"Spoof", 1)),
                ):
                    with self.subTest(location=location, token=token, mutation=mutation):
                        with self.assertRaises(HarmonyReleaseArtifactError):
                            self.inspect(self.write_hap(**{location: bad}))
        for token in FORBIDDEN_CAPABILITY_INTENT_CODEC_TOKENS + HARMONY_RETIRED_PRODUCT_MARKERS:
            with self.subTest(retired=token), self.assertRaises(HarmonyReleaseArtifactError):
                self.inspect(self.write_hap(module_bytes=module + b"\0" + token))
        for token in (
            HARMONY_PRODUCT_MARKER, HARMONY_AUTHENTICATED_RECORD_MARKER,
        ) + COMMON_MODULE_EVIDENCE + STANDARD_MODULE_EVIDENCE:
            for replacement in (b"", token + b"Spoof"):
                with self.subTest(required=token, replacement=replacement):
                    with self.assertRaises(HarmonyReleaseArtifactError):
                        self.inspect(
                            self.write_hap(module_bytes=module.replace(token, replacement, 1))
                        )

    def test_token_boundary_accepts_only_canonical_ark_uleb_string_shapes(self) -> None:
        token = b"coreMediaRecoveryWireEncode"
        self.assertTrue(_contains_token(b"plain\0" + token + b"\0", token, b"AO"))
        self.assertTrue(_contains_token(b"\x37" + token + b"\0", token, b"AO"))
        self.assertTrue(_contains_token(b"real\0\x37" + token + b"\0", token, b"AO"))
        self.assertFalse(_contains_token(b"name\x37" + token + b"\0", token, b"AO"))
        self.assertFalse(_contains_token(b"\x36" + token + b"\0", token, b"AO"))
        self.assertFalse(_contains_token(b"\xb7\x00" + token + b"\0", token, b"AO"))
        self.assertTrue(_contains_token(b"\x39A" + token + b"\0", token, b"AO"))
        self.assertTrue(_contains_token(b"real\0\x39A" + token + b"\0", token, b"AO"))
        self.assertFalse(_contains_token(b"name\x39A" + token + b"\0", token, b"AO"))
        self.assertFalse(_contains_token(b"\x37A" + token + b"\0", token, b"AO"))
        self.assertFalse(_contains_token(b"\xb9\x00A" + token + b"\0", token, b"AO"))
        self.assertFalse(_contains_token(b"name" + token + b"\0", token, b"AO"))
        self.assertFalse(_contains_token(b"nameA" + token + b"\0", token, b"AO"))
        self.assertFalse(_contains_token(b"\x37" + token + b"Spoof\0", token, b"AO"))

    def test_signature_is_checked_before_archive_metadata(self) -> None:
        invalid = self.root / "unsigned-release.hap"
        invalid.write_bytes(b"not a zip and not signed")
        verifier = FakeVerifier(accepted=False)
        with self.assertRaisesRegex(HarmonyReleaseArtifactError, "fixture verifier rejected"):
            self.inspect(invalid, verifier)
        self.assertEqual([invalid], verifier.calls)

    def test_official_verifier_pins_leaf_and_cleans_environment(self) -> None:
        hap = self.write_hap()
        tool = self.root / "hap-sign-tool.jar"
        tool.write_bytes(b"fixture jar")
        java = self.root / "fake-java"
        leaf_der = fixture_certificate("Fixture Leaf", "Fixture Root", 1)
        root_der = fixture_certificate("Fixture Root", "Fixture Root", 2)
        java.write_text(
            """#!/bin/sh
set -eu
for variable in JAVA_TOOL_OPTIONS JDK_JAVA_OPTIONS _JAVA_OPTIONS CLASSPATH LIBPATH SHLIB_PATH; do
  eval "present=\${$variable+x}"; [ -z "$present" ] || exit 88
done
if env | grep -E '^(DYLD_|LD_)' >/dev/null; then exit 88; fi
cert=''; profile=''
while [ "$#" -gt 0 ]; do
  case "$1" in
    -outCertChain) cert="$2"; shift 2 ;;
    -outProfile) profile="$2"; shift 2 ;;
    *) shift ;;
  esac
done
printf '%%s\n' '-----BEGIN CERTIFICATE-----' '%s' '-----END CERTIFICATE-----' \
  '-----BEGIN CERTIFICATE-----' '%s' '-----END CERTIFICATE-----' > "$cert"
printf 'fixture profile\n' > "$profile"
printf 'Verify Success\n'
"""
            % (
                base64.b64encode(root_der).decode("ascii"),
                base64.b64encode(leaf_der).decode("ascii"),
            ),
            encoding="utf-8",
        )
        java.chmod(0o755)
        digest = hashlib.sha256(leaf_der).hexdigest()
        poison = {
            "JAVA_TOOL_OPTIONS": "-javaagent:/tmp/fixture-agent.jar",
            "DYLD_INSERT_LIBRARIES": "/tmp/fixture-dyld.dylib",
            "LD_PRELOAD": "/tmp/fixture-preload.so",
        }
        with mock.patch.dict(os.environ, poison, clear=False):
            verifier = OfficialHapSignVerifier(java, tool, digest)
            self.assertEqual(digest, verifier.verify(hap))
            self.assertEqual(
                (digest, b"fixture profile\n"), verifier.verify_with_profile(hap)
            )
        with self.assertRaises(HarmonyReleaseArtifactError) as pin_error:
            OfficialHapSignVerifier(java, tool, "b" * 64).verify(hap)
        self.assertEqual("signer-digest", pin_error.exception.code)
        no_outputs = self.root / "fake-java-no-outputs"
        no_outputs.write_text("#!/bin/sh\nprintf 'Verify Success\\n'\n", encoding="utf-8")
        no_outputs.chmod(0o755)
        with self.assertRaises(HarmonyReleaseArtifactError) as output_error:
            OfficialHapSignVerifier(no_outputs, tool, digest).verify(hap)
        self.assertEqual("signature-invalid", output_error.exception.code)

    def test_native_library_surface_runtime_and_format_are_exact(self) -> None:
        observer = "sc_harmony_core_abi_observe_fd_v1"
        additions = {
            "sc_core_abi_identity_v1",
            "sc_input_sequenced_encode_v1",
            "sc_input_sequenced_decode_v1",
            "sc_harmony_authenticated_records_active_marker_v1",
            "sc_record_context_derive_v1",
            "sc_record_sealer_new_v1",
            "sc_record_sealer_free_v1",
            "sc_record_opener_new_v1",
            "sc_record_opener_free_v1",
            "sc_record_seal_v1",
            "sc_record_open_v1",
            observer,
        } | set(CAPABILITY_WIRE_CODEC_ABI_SYMBOLS)
        self.assertEqual(47, len(CORE_COMPATIBILITY_ABI_SYMBOLS))
        self.assertTrue(additions.issubset(REQUIRED_NATIVE_SYMBOLS))
        for symbol in sorted(additions | {"sc_core_abi_version_v1"}):
            with self.subTest(missing=symbol), self.assertRaises(HarmonyReleaseArtifactError):
                self.inspect(self.write_hap(), symbols=set(REQUIRED_NATIVE_SYMBOLS) - {symbol})
        for extra in (observer, "sc_harmony_core_abi_observe_fd_v2"):
            with self.subTest(extra=extra), self.assertRaises(HarmonyReleaseArtifactError):
                self.inspect(self.write_hap(), symbols=list(REQUIRED_NATIVE_SYMBOLS) + [extra])
        for leaked in (
            "sc_core_test_panic_v1",
            "sc_harmony_core_bridge_smoke_v1",
            "_Z25RunCorePolicySmokeFixturev",
        ):
            with self.subTest(leaked=leaked), self.assertRaises(HarmonyReleaseArtifactError):
                self.inspect(self.write_hap(), symbols=set(REQUIRED_NATIVE_SYMBOLS) | {leaked})
        duplicate = self.write_hap(name="duplicate-library.hap")
        with zipfile.ZipFile(duplicate, "a") as archive:
            archive.writestr("lib/arm64-v8a/libsuperconnect.so", b"duplicate")
        with self.assertRaises(HarmonyReleaseArtifactError) as duplicate_error:
            self.inspect(duplicate)
        self.assertEqual("native-library", duplicate_error.exception.code)
        shared = self.write_hap(name="shared-runtime.hap")
        with zipfile.ZipFile(shared, "a") as archive:
            archive.writestr("libs/arm64-v8a/libc++_shared.so", b"shared")
        with self.assertRaises(HarmonyReleaseArtifactError) as shared_error:
            self.inspect(shared)
        self.assertEqual("native-runtime", shared_error.exception.code)
        malformed = self.write_hap(name="malformed.hap", native_bytes=b"not-an-elf")
        with self.assertRaises(HarmonyReleaseArtifactError) as malformed_error:
            self.inspect(malformed)
        self.assertEqual("native-elf", malformed_error.exception.code)
        dynamic = self.write_hap(
            name="dynamic-stl.hap",
            native_bytes=elf64_aarch64("libc.so", "libc++_shared.so"),
        )
        with self.assertRaises(HarmonyReleaseArtifactError) as dynamic_error:
            self.inspect(dynamic)
        self.assertEqual("native-runtime", dynamic_error.exception.code)

    def test_metadata_bundle_and_app_pack_fail_closed(self) -> None:
        debug = self.write_hap(
            module_mutator=lambda value: value["app"].update(debug=True),
        )
        with self.assertRaises(HarmonyReleaseArtifactError) as debug_error:
            self.inspect(debug)
        self.assertEqual("release-mode", debug_error.exception.code)
        missing_debug = self.write_hap(
            module_mutator=lambda value: value["app"].pop("debug"),
            name="missing-module-debug.hap",
        )
        with self.assertRaises(HarmonyReleaseArtifactError) as missing_debug_error:
            self.inspect(missing_debug)
        self.assertEqual("metadata-invalid", missing_debug_error.exception.code)
        mismatch = self.write_hap(
            pack_mutator=lambda value: value["summary"]["app"]["version"].update(build="4"),
            name="metadata-mismatch.hap",
        )
        with self.assertRaises(HarmonyReleaseArtifactError) as mismatch_error:
            self.inspect(mismatch)
        self.assertEqual("metadata-mismatch", mismatch_error.exception.code)
        wrong_version = self.write_hap(
            pack_mutator=lambda value: value["summary"]["app"]["version"].update(
                name="9.9.9"
            ),
            name="wrong-version.hap",
        )
        with self.assertRaises(HarmonyReleaseArtifactError) as version_error:
            self.inspect(wrong_version)
        self.assertEqual("metadata-mismatch", version_error.exception.code)
        wrong_bundle = self.write_hap(
            pack_mutator=lambda value: value["summary"]["app"].update(bundleName="other"),
            module_mutator=lambda value: value["app"].update(bundleName="other"),
            name="wrong-bundle.hap",
        )
        with self.assertRaises(HarmonyReleaseArtifactError) as bundle_error:
            self.inspect(wrong_bundle)
        self.assertEqual("bundle-identity", bundle_error.exception.code)
        tablet_only = self.write_hap(
            pack_mutator=lambda value: (
                value["summary"]["modules"][0].update(deviceType=["tablet"]),
                value["packages"][0].update(deviceType=["tablet"]),
            ),
            module_mutator=lambda value: value["module"].update(deviceTypes=["tablet"]),
            name="tablet-only.hap",
        )
        with self.assertRaises(HarmonyReleaseArtifactError) as tablet_error:
            self.inspect(tablet_only)
        self.assertEqual("module-identity", tablet_error.exception.code)
        package_mismatch = self.write_app(package_name="other-product")
        with self.assertRaises(HarmonyReleaseArtifactError) as package_error:
            self.inspect(package_mismatch)
        self.assertEqual("metadata-mismatch", package_error.exception.code)
        app = self.write_app()
        extra = self.write_hap(name="extra.hap")
        with zipfile.ZipFile(app, "a") as archive:
            archive.write(extra, extra.name)
        with self.assertRaises(HarmonyReleaseArtifactError) as count_error:
            self.inspect(app)
        self.assertEqual("app-hap-count", count_error.exception.code)
        outer = self.write_app()
        with warnings.catch_warnings():
            warnings.simplefilter("ignore", UserWarning)
            with zipfile.ZipFile(outer, "a") as archive:
                pack, _, _ = self.metadata()
                pack["summary"]["app"]["version"]["name"] = "9.9.9"
                archive.writestr("pack.info", json.dumps(pack))
        with self.assertRaises(HarmonyReleaseArtifactError) as outer_error:
            self.inspect(outer)
        self.assertIn(
            outer_error.exception.code, {"archive-duplicate-entry", "metadata-mismatch"}
        )

    def test_llvm_nm_adapter_and_explicit_directories(self) -> None:
        library = self.root / "libsuperconnect.so"
        library.write_bytes(b"fixture ELF")
        llvm_nm = self.root / "fake-llvm-nm"
        llvm_nm.write_text(
            "#!/bin/sh\nprintf '00000000 T sc_core_abi_version_v1\\n'\n"
            "printf '00000008 T sc_harmony_wire_active_marker_v1\\n'\n",
            encoding="utf-8",
        )
        llvm_nm.chmod(0o755)
        self.assertEqual(
            ["sc_core_abi_version_v1", "sc_harmony_wire_active_marker_v1"],
            OfficialLlvmNmSymbolInspector(llvm_nm).symbols(library),
        )
        hap = self.write_hap(name="explicit-directories.hap")
        with zipfile.ZipFile(hap, "a") as archive:
            archive.writestr("resources/", b"")
            archive.writestr("resources/base/", b"")
        self.assertEqual("com.superconnect.pad", self.inspect(hap)["bundleId"])


if __name__ == "__main__":
    unittest.main()
