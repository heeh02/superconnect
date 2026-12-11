#!/usr/bin/env python3
"""Failure-injection tests for the private Harmony device-debug builder."""
from __future__ import annotations

import copy
import importlib.util
import json
import os
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tools"))
sys.path.insert(0, str(ROOT / "tools" / "tests"))
BUILDER_PATH = ROOT / "tools" / "build-harmony-device-debug.py"
SPEC = importlib.util.spec_from_file_location("build_harmony_device_debug", BUILDER_PATH)
assert SPEC is not None and SPEC.loader is not None
BUILDER = importlib.util.module_from_spec(SPEC)
sys.modules[SPEC.name] = BUILDER
SPEC.loader.exec_module(BUILDER)
BuildDependencies = BUILDER.BuildDependencies
BuildRequest = BUILDER.BuildRequest
DebugBuildError = BUILDER.DebugBuildError
build_harmony_device_debug = BUILDER.build_harmony_device_debug
from harmony_device_install.contracts import load_build_evidence  # noqa: E402
from harmony_device_debug_test_support import (  # noqa: E402
    StaticArtifactVerifier,
    StaticProfileVerifier,
)

class HarmonyDeviceDebugBuilderTests(unittest.TestCase):
    def setUp(self) -> None:
        self.temporary = tempfile.TemporaryDirectory(prefix="sc-harmony-debug-builder-")
        self.root = Path(self.temporary.name)
        self.repo = self.root / "repository"
        self.repo.mkdir()
        self.deveco = self.root / "deveco"
        self.hvigor_home = self.root / "hvigor-home"
        self.hvigor_home.mkdir(mode=0o700)
        self.output = self.root / "result"
        self.fixture_mode = "ok"
        self._write_repository()
        self._write_deveco()
        self._write_private_profile()
        self.source_sha = self._commit()
    def tearDown(self) -> None:
        self.temporary.cleanup()

    @staticmethod
    def _write(path: Path, content: str | bytes, mode: int = 0o644) -> None:
        path.parent.mkdir(parents=True, exist_ok=True)
        if isinstance(content, bytes):
            path.write_bytes(content)
        else:
            path.write_text(content, encoding="utf-8")
        path.chmod(mode)

    def _write_repository(self) -> None:
        (self.repo / "tools").mkdir(parents=True, exist_ok=True)
        shutil.copy2(
            ROOT / "tools" / "build-harmony-device-debug.py",
            self.repo / "tools" / "build-harmony-device-debug.py",
        )
        self._write(
            self.repo / "tools" / "build-core-ffi.sh",
            """#!/bin/sh
set -eu
out="$SC_CORE_FFI_OUTPUT_ROOT/aarch64-unknown-linux-ohos/ffi-release"
mkdir -p "$out"
printf 'canonical fixture archive' > "$out/libsuperconnect_core.a"
printf '{"abi":"fixture"}\n' > "$out/core-abi-manifest-v1.json"
sha=$(git rev-parse HEAD)
tree=$(git rev-parse 'HEAD^{tree}')
artifact=$(shasum -a 256 "$out/libsuperconnect_core.a" | awk '{print $1}')
manifest=$(shasum -a 256 "$out/core-abi-manifest-v1.json" | awk '{print $1}')
dirty=false
source_sha="$sha"
case "$(sed -n '1p' fixture-mode)" in
  dirty-source) printf '\n' >> harmony/AppScope/app.json5 ;;
  forged-core) source_sha=0000000000000000000000000000000000000000 ;;
esac
/usr/bin/python3 - "$out/core-ffi-receipt-v1.json" "$source_sha" "$tree" "$artifact" "$manifest" <<'PY'
import json,sys
p,sha,tree,artifact,manifest=sys.argv[1:]
value={
 "contract":{"name":"superconnect.core-ffi-receipt","version":1},
 "source":{"gitSha":sha,"gitTree":tree,"dirty":False},
 "build":{"target":"aarch64-unknown-linux-ohos","profile":"ffi-release","variant":"full","rustVersion":"1.97.1"},
 "inputs":{"abiManifestSha256":manifest},
 "artifact":{"file":"libsuperconnect_core.a","sha256":artifact,"size":25},
}
open(p,"w").write(json.dumps(value,sort_keys=True,separators=(",",":"))+"\\n")
PY
printf 'fake core build complete\n'
""",
            0o700,
        )
        self._write(
            self.repo / "tools" / "core_ffi_receipt.py",
            """#!/usr/bin/env python3
import pathlib,sys
args=sys.argv[1:]
receipt=pathlib.Path(args[args.index('--receipt')+1])
if not receipt.is_file():
    raise SystemExit(1)
print('core-ffi-receipt-valid target=aarch64-unknown-linux-ohos artifactSha256=fixture')
""",
            0o700,
        )
        self._write(
            self.repo / "tools" / "build-commercial-ffi.sh",
            """#!/bin/sh
set -eu
mode=$(sed -n '1p' fixture-mode)
[ "$mode" = dirty-commercial ] && printf '\n' >> harmony/AppScope/app.json5
[ "$mode" = missing-commercial ] && { printf 'fixture omitted commercial archive\n'; exit 0; }
out="$SC_COMMERCIAL_FFI_OUTPUT_ROOT/aarch64-unknown-linux-ohos/ffi-release"
mkdir -p "$out"
printf 'commercial fixture archive' > "$out/libsuperconnect_commercial.a"
printf 'fake commercial build complete\n'
""",
            0o700,
        )
        self._write(
            self.repo / "tools" / "with-rust-toolchain.sh",
            """#!/bin/sh
set -eu
case "$*" in
  'rustc --print sysroot') printf '%s/.fixture-rust\n' "$PWD" ;;
  'rustc -vV') printf 'rustc fixture\nhost: fixture-host\n' ;;
  *) exit 89 ;;
esac
""",
            0o700,
        )
        self._write(self.repo / "tools" / "lib" / "rust-toolchain.sh", "# fixture\n")
        self._write(
            self.repo / ".fixture-rust/lib/rustlib/fixture-host/bin/llvm-nm",
            "#!/bin/sh\nprintf 'sc_commercial_grant_verify_v1\\n'\n",
            0o700,
        )
        for relative, content in (
            ("commercial/rust/Cargo.toml", "[package]\nname='fixture'\nversion='0.1.0'\n"),
            ("commercial/rust/Cargo.lock", "version = 4\n"),
            ("commercial/include/superconnect_commercial.h", "#pragma once\n"),
            ("rust-toolchain.toml", "[toolchain]\nchannel='1.97.1'\n"),
        ):
            self._write(self.repo / relative, content)
        base = {
            "app": {
                "signingConfigs": [],
                "products": [{
                    "name": "default",
                    "bundleName": "com.superconnect.pad",
                    "targetSdkVersion": "6.1.1(24)",
                    "compatibleSdkVersion": "6.1.0(23)",
                    "runtimeOS": "HarmonyOS",
                }],
                "buildModeSet": [{"name": "debug"}, {"name": "release"}],
            },
            "modules": [{
                "name": "entry",
                "srcPath": "./entry",
                "targets": [{"name": "default", "applyToProducts": ["default"]}],
            }],
        }
        self._write(
            self.repo / "harmony" / "build-profile.json5",
            json.dumps(base, indent=2) + "\n",
        )
        entry_profile = {
            "apiType": "stageMode",
            "buildOption": {
                "externalNativeOptions": {
                    "path": "./src/main/cpp/CMakeLists.txt",
                    "arguments": "-DOHOS_STL=c++_static",
                    "cppFlags": "",
                    "abiFilters": ["arm64-v8a"],
                }
            },
            "targets": [{
                "name": "default",
                "source": {"sourceRoots": ["./src/standard"]},
                "output": {"artifactName": "superconnect-standard"},
            }],
        }
        self._write(
            self.repo / "harmony" / "entry" / "build-profile.json5",
            json.dumps(entry_profile, indent=2) + "\n",
        )
        self._write(
            self.repo / "harmony" / "AppScope" / "app.json5",
            json.dumps({
                "app": {
                    "bundleName": "com.superconnect.pad",
                    "versionCode": 1000004,
                    "versionName": "1.0.0",
                    "buildVersion": "2",
                }
            }) + "\n",
        )
        self._write(
            self.repo / "harmony" / "entry" / "src" / "main" / "module.json5",
            json.dumps({
                "module": {
                    "name": "entry",
                    "type": "entry",
                    "deviceTypes": ["phone", "tablet"],
                    "deliveryWithInstall": True,
                }
            }) + "\n",
        )
        lock = {"packages": {}}
        self._write(
            self.repo / "harmony" / "oh-package-lock.json5",
            json.dumps(lock, sort_keys=True) + "\n",
        )
        self._write(
            self.repo / "harmony" / "entry" / "oh-package-lock.json5",
            json.dumps(lock, sort_keys=True) + "\n",
        )
        self._write(
            self.repo / "harmony" / "oh_modules" / ".ohpm" / "lock.json5",
            json.dumps(lock, sort_keys=True) + "\n",
        )
        self._write(
            self.repo / "harmony" / "oh_modules" / "fixture-dependency.txt",
            "canonical dependency tree\n",
        )
        self._write(self.repo / "fixture-mode", self.fixture_mode + "\n")
        self._write(
            self.repo / ".gitignore",
            ".build/\nharmony/entry/build/\nharmony/oh_modules/\n",
        )

    def _write_deveco(self) -> None:
        for relative, executable in (
            ("tools/hvigor/bin/hvigorw", True),
            ("tools/node/bin/node", True),
            ("jbr/Contents/Home/bin/java", True),
            ("sdk/default/openharmony/native/llvm/bin/llvm-nm", True),
            ("sdk/default/hms/toolchains/lib/Provisionsigntool.jar", False),
            ("sdk/default/openharmony/toolchains/lib/hap-sign-tool.jar", False),
        ):
            path = self.deveco / relative
            if relative.endswith("hvigorw"):
                content = """#!/bin/sh
set -eu
grep -q 'SUPERCONNECT_CORE_ARCHIVE_MODE=verified-prebuilt' entry/build-profile.json5 || exit 81
grep -q 'signingConfigs' build-profile.json5 || exit 82
test -f ../.build/commercial-ffi/aarch64-unknown-linux-ohos/ffi-release/libsuperconnect_commercial.a || exit 83
mkdir -p entry/build/default/outputs/default
mode=$(sed -n '1p' ../fixture-mode)
printf 'unsigned debug fixture hap' > entry/build/default/outputs/default/superconnect-standard-unsigned.hap
[ "$mode" = unsigned-only ] || printf 'signed debug fixture hap' > entry/build/default/outputs/default/superconnect-standard.hap
[ "$mode" = extra-hap ] && printf 'unexpected hap' > entry/build/default/outputs/default/extra.hap
[ "$mode" = mutate-dependencies ] && printf 'changed\n' >> oh_modules/fixture-dependency.txt
printf 'fake hvigor debug signed build complete\n'
"""
            elif relative.endswith("llvm-nm"):
                content = "#!/bin/sh\nexit 91\n"
            else:
                content = "#!/bin/sh\nexit 0\n" if executable else b"fixture tool"
            self._write(path, content, 0o700 if executable else 0o600)

    def _write_private_profile(self, mode: int = 0o600) -> None:
        self.material = self.root / "private-material"
        self.material.mkdir(exist_ok=True, mode=0o700)
        self.certificate = self.material / "debug.cer"
        self.profile = self.material / "debug.p7b"
        self.store = self.material / "debug.p12"
        self._write(self.certificate, b"\x30\x03\x02\x01\x01", 0o600)
        self._write(self.profile, b"private-target-id-never-published", 0o600)
        self._write(self.store, b"private-key-store", 0o600)
        base = json.loads((self.repo / "harmony" / "build-profile.json5").read_text())
        base["app"]["signingConfigs"] = [{
            "name": "debug",
            "type": "HarmonyOS",
            "material": {
                "certpath": str(self.certificate),
                "storePassword": "fixture-store-secret",
                "keyAlias": "superconnect-debug",
                "keyPassword": "fixture-key-secret",
                "profile": str(self.profile),
                "signAlg": "SHA256withECDSA",
                "storeFile": str(self.store),
            },
        }]
        base["app"]["products"][0]["signingConfig"] = "debug"
        self.private_profile = self.root / "private-build-profile.json5"
        self._write(self.private_profile, json.dumps(base, indent=2) + "\n", mode)

    def _commit(self) -> str:
        subprocess.run(["git", "init", "-q", str(self.repo)], check=True)
        subprocess.run(
            ["git", "-C", str(self.repo), "config", "user.email", "fixture@example.invalid"],
            check=True,
        )
        subprocess.run(
            ["git", "-C", str(self.repo), "config", "user.name", "Fixture"], check=True
        )
        subprocess.run(["git", "-C", str(self.repo), "add", "."], check=True)
        subprocess.run(
            ["git", "-C", str(self.repo), "commit", "-q", "-m", "fixture"], check=True
        )
        return subprocess.check_output(
            ["git", "-C", str(self.repo), "rev-parse", "HEAD"], text=True
        ).strip()

    def _recommit_mode(self, mode: str, *, stale: bool = False) -> None:
        (self.repo / "fixture-mode").write_text(mode + "\n", encoding="utf-8")
        if stale:
            stale_hap = (
                self.repo / "harmony" / "entry" / "build" / "default" / "outputs"
                / "default" / "stale.hap"
            )
            self._write(stale_hap, b"old committed artifact")
            os.utime(stale_hap, (1, 1))
            subprocess.run(
                ["git", "-C", str(self.repo), "add", "-f", str(stale_hap)], check=True
            )
        subprocess.run(["git", "-C", str(self.repo), "add", "."], check=True)
        subprocess.run(
            ["git", "-C", str(self.repo), "commit", "-q", "-m", mode], check=True
        )
        self.source_sha = subprocess.check_output(
            ["git", "-C", str(self.repo), "rev-parse", "HEAD"], text=True
        ).strip()

    def _build(
        self,
        *,
        profile_verifier: StaticProfileVerifier | None = None,
        artifact_verifier: StaticArtifactVerifier | None = None,
    ) -> dict[str, object]:
        return build_harmony_device_debug(
            self.repo,
            BuildRequest(
                source_sha=self.source_sha,
                private_build_profile=self.private_profile,
                output_dir=self.output,
                deveco=self.deveco,
                hvigor_user_home=self.hvigor_home,
            ),
            BuildDependencies(
                profile_verifier=profile_verifier or StaticProfileVerifier(),
                artifact_verifier=artifact_verifier or StaticArtifactVerifier(),
            ),
        )

    def test_exact_detached_source_build_publishes_private_debug_evidence_only(self) -> None:
        profile_verifier, artifact_verifier = (
            StaticProfileVerifier(), StaticArtifactVerifier()
        )
        receipt = self._build(
            profile_verifier=profile_verifier,
            artifact_verifier=artifact_verifier,
        )
        self.assertEqual(
            ["DEBUG_SIDELOAD_ONLY", "NOT_STORE_EVIDENCE"], receipt["classification"]
        )
        self.assertEqual(self.source_sha, receipt["source"]["gitSha"])
        self.assertEqual("DETACHED_EXACT_SHA", receipt["source"]["checkout"])
        self.assertFalse(receipt["source"]["dirty"])
        self.assertEqual("debug", receipt["product"]["buildMode"])
        self.assertTrue(receipt["product"]["moduleDebug"])
        self.assertEqual(["phone", "tablet"], receipt["product"]["deviceTypes"])
        self.assertEqual(["receiver", "sender"], receipt["product"]["roles"])
        self.assertEqual("VERIFIED", receipt["core"]["receiptStatus"])
        self.assertEqual("VERIFIED", receipt["commercial"]["receiptStatus"])
        self.assertEqual(
            "libsuperconnect_commercial.a", receipt["commercial"]["archiveFile"]
        )
        self.assertEqual("STAGED_AND_LOCK_BOUND", receipt["dependencies"]["status"])
        self.assertEqual(
            "ACCOUNTED_NOT_PUBLISHED",
            receipt["artifact"]["hvigorOutputSet"]["unsignedCompanion"]["status"],
        )
        self.assertEqual(
            {"build.raw.log", "build-receipt-v1.json", receipt["artifact"]["file"]},
            {item.name for item in self.output.iterdir()},
        )
        self.assertEqual(1, len(profile_verifier.calls))
        self.assertEqual(1, len(artifact_verifier.calls))
        self.assertEqual("superconnect-standard.hap", artifact_verifier.calls[0][0].name)
        published = b"".join(
            item.read_bytes() for item in self.output.iterdir() if item.is_file()
        )
        for forbidden in (
            b"fixture-store-secret",
            b"fixture-key-secret",
            b"private-target-id-never-published",
            str(self.private_profile).encode(),
            str(self.profile).encode(),
            str(self.store).encode(),
        ):
            self.assertNotIn(forbidden, published)
        parsed = json.loads(
            (self.output / "build-receipt-v1.json").read_text(encoding="utf-8")
        )
        self.assertEqual(receipt, parsed)
        install_input = load_build_evidence(
            self.repo, self.output / "build-receipt-v1.json"
        )
        self.assertEqual(receipt, install_input.document)

    def test_existing_output_is_never_overwritten(self) -> None:
        self.output.mkdir()
        sentinel = self.output / "owned.txt"
        sentinel.write_text("keep", encoding="utf-8")
        with self.assertRaisesRegex(DebugBuildError, "output-must-be-new"):
            self._build()
        self.assertEqual("keep", sentinel.read_text(encoding="utf-8"))

    def test_artifact_identity_mutations_fail_closed(self) -> None:
        mutations = (
            ("bundleId", "com.example.other"),
            ("version", "0.2.0"),
            ("debug", False),
            ("module.deviceTypes", ["tablet"]),
            ("capabilities", ["authenticated-records", "tcp-receiver", "udp-receiver"]),
            ("roles", ["receiver"]),
            ("productMarkers", ["sc_harmony_free_composition_v1"]),
            ("coreAbiComposition", "UNKNOWN"),
        )
        for index, mutation in enumerate(mutations):
            with self.subTest(mutation=mutation):
                self.output = self.root / ("mutation-%d" % index)
                with self.assertRaisesRegex(DebugBuildError, "artifact-identity-binding"):
                    self._build(artifact_verifier=StaticArtifactVerifier(mutation=mutation))

    def test_stale_or_dirty_build_inputs_are_rejected(self) -> None:
        self._recommit_mode("stale", stale=True)
        with self.assertRaisesRegex(DebugBuildError, "stale-artifact-before-build"):
            self._build()

        for mode, error in (
            ("dirty-source", "source-dirty-after-core"),
            ("dirty-commercial", "source-dirty-after-commercial"),
            ("missing-commercial", "commercial-archive-missing"),
            ("extra-hap", "unexpected-debug-hap"),
            ("unsigned-only", "signed-debug-hap-missing"),
            ("mutate-dependencies", "dependency-tree-changed"),
        ):
            with self.subTest(mode=mode):
                second = HarmonyDeviceDebugBuilderTests(methodName="runTest")
                second.setUp()
                try:
                    second._recommit_mode(mode)
                    with self.assertRaisesRegex(DebugBuildError, error):
                        second._build()
                finally:
                    second.tearDown()

    def test_core_receipt_source_mutation_is_rejected(self) -> None:
        self._recommit_mode("forged-core")
        with self.assertRaisesRegex(DebugBuildError, "core-receipt-source-binding"):
            self._build()

    def test_official_verifier_failures_and_post_verify_mutation_are_rejected(self) -> None:
        with self.assertRaisesRegex(DebugBuildError, "official-profile-verifier-failed"):
            self._build(profile_verifier=StaticProfileVerifier(fail=True))
        self.output = self.root / "hap-failure"
        with self.assertRaisesRegex(DebugBuildError, "official-hap-verifier-failed"):
            self._build(artifact_verifier=StaticArtifactVerifier(fail=True))
        self.output = self.root / "changed-hap"
        with self.assertRaisesRegex(DebugBuildError, "artifact-changed"):
            self._build(artifact_verifier=StaticArtifactVerifier(mutate_file=True))

    def test_private_profile_and_material_permissions_are_fail_closed(self) -> None:
        self.private_profile.chmod(0o644)
        with self.assertRaisesRegex(DebugBuildError, "private-profile-permissions"):
            self._build()
        self.private_profile.chmod(0o600)
        self.output = self.root / "material-symlink"
        self.store.unlink()
        self.store.symlink_to(self.profile)
        with self.assertRaisesRegex(DebugBuildError, "private-material-file"):
            self._build()

if __name__ == "__main__":
    unittest.main()
