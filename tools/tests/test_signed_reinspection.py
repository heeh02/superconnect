#!/usr/bin/env python3
"""Deterministic source/tool binding tests for signed artifact reinspection."""

from __future__ import annotations

import hashlib
import importlib.util
import json
import os
import subprocess
import sys
import tempfile
import types
import unittest
from pathlib import Path
from unittest import mock


ROOT = Path(__file__).resolve().parents[2]
GATE_DIR = ROOT / "tools/gates"
sys.path.insert(0, str(GATE_DIR))
sys.path.insert(0, str(ROOT / "tools"))
MODULE_PATH = GATE_DIR / "signed_reinspection.py"
SPEC = importlib.util.spec_from_file_location("signed_reinspection_tests", MODULE_PATH)
assert SPEC and SPEC.loader
REINSPECTION = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(REINSPECTION)
import validate_evidence  # noqa: E402
import gate_contract  # noqa: E402
import gate_ipados_signed_reinspection  # noqa: E402

CORE_RECEIPT_SPEC = importlib.util.spec_from_file_location(
    "core_ffi_receipt_fixture", ROOT / "tools/core_ffi_receipt.py"
)
assert CORE_RECEIPT_SPEC and CORE_RECEIPT_SPEC.loader
CORE_RECEIPT = importlib.util.module_from_spec(CORE_RECEIPT_SPEC)
CORE_RECEIPT_SPEC.loader.exec_module(CORE_RECEIPT)


class SignedReinspectionBindingTests(unittest.TestCase):
    @staticmethod
    def tool_rows(platform: str, digest: str = "a" * 64):
        return [{
            "id": platform + "-fixture-tool",
            "path": "/fixed/" + platform + "/tool",
            "sha256": digest,
            "size": 123,
            "executable": True,
        }]

    def test_source_and_tool_bundle_digest_is_reproducible(self) -> None:
        provider = lambda platform: self.tool_rows(platform)
        first = REINSPECTION.inspector_binding("macos", tool_identity_provider=provider)
        second = REINSPECTION.inspector_binding("macos", tool_identity_provider=provider)
        self.assertEqual(first, second)
        payload = {key: value for key, value in first.items() if key != "inspectorDigest"}
        expected = hashlib.sha256(REINSPECTION.runner.canonical_json(payload)).hexdigest()
        self.assertEqual(expected, first["inspectorDigest"])
        self.assertIn("tools/gates/signed_reinspection.py", {
            row["path"] for row in first["sources"]
        })

    def test_tool_byte_identity_mutation_changes_inspector_digest(self) -> None:
        first = REINSPECTION.inspector_binding(
            "harmonyos", tool_identity_provider=lambda platform: self.tool_rows(platform)
        )
        second = REINSPECTION.inspector_binding(
            "harmonyos",
            tool_identity_provider=lambda platform: self.tool_rows(platform, "b" * 64),
        )
        self.assertNotEqual(first["inspectorDigest"], second["inspectorDigest"])

    def test_ipados_binding_covers_gate_and_core_ffi_authority_and_mutation(self) -> None:
        provider = lambda platform: self.tool_rows(platform)
        binding = REINSPECTION.inspector_binding("ipados", tool_identity_provider=provider)
        source_paths = {row["path"] for row in binding["sources"]}
        self.assertTrue({
            "tools/gates/gate_contract.py", "tools/gates/gate_orchestrator.py",
            "tools/gates/gate_source.py", "tools/gates/gate_execution.py",
                "tools/gates/runner.py", "tools/gates/gate_ipados_signed_reinspection.py",
            "tools/build-core-ffi.sh", "tools/with-rust-toolchain.sh",
            "tools/lib/rust-toolchain.sh", "tools/core_ffi_receipt.py",
        } <= source_paths)
        original = Path.read_bytes
        target = ROOT / "tools/gates/gate_contract.py"

        def mutated(path: Path):
            raw = original(path)
            return raw + b"\nmutation\n" if path == target else raw

        with mock.patch.object(Path, "read_bytes", new=mutated):
            changed = REINSPECTION.inspector_binding(
                "ipados", tool_identity_provider=provider
            )
        self.assertNotEqual(binding["inspectorDigest"], changed["inspectorDigest"])

    def test_rustup_symlink_binds_link_text_and_resolved_executable(self) -> None:
        with tempfile.TemporaryDirectory(prefix="sc-rustup-link-") as directory:
            root = Path(directory)
            first = root / "rustup-first"
            second = root / "rustup-second"
            launcher = root / "rustup"
            first.write_bytes(b"first\n")
            second.write_bytes(b"second\n")
            first.chmod(0o700)
            second.chmod(0o700)
            launcher.symlink_to(first.name)
            initial = REINSPECTION._rustup_identity_rows("ipados", launcher)
            launcher.unlink()
            launcher.symlink_to(second.name)
            changed = REINSPECTION._rustup_identity_rows("ipados", launcher)
        self.assertNotEqual(initial, changed)
        self.assertEqual("rustup-launcher", initial[0]["id"])
        self.assertEqual("rustup-resolved", initial[1]["id"])

    def test_real_host_ipados_tool_identity_is_hashed_or_explicitly_blocked(self) -> None:
        try:
            rows = REINSPECTION.official_tool_identities("ipados")
        except REINSPECTION.InspectorUnavailable as error:
            self.assertIn("unavailable", error.detail.lower())
            return
        ids = {row["id"] for row in rows}
        self.assertTrue({"rustup", "rustup-launcher", "rustup-resolved"} & ids)
        by_id = {row["id"]: row for row in rows}
        self.assertEqual("ipados/reinspect-app-store-artifact.sh", by_id["ipados-reinspector"]["path"])

    def test_wired_signed_release_sets_use_v3_manifest_verifier(self) -> None:
        document = {
            "release": {"gitSha": "2" * 40},
            "artifacts": [
                {"platform": "macos", "signing": {"verified": True, "certificateSha256": "a" * 64}},
                {"platform": "harmonyos", "signing": {"verified": True, "certificateSha256": "b" * 64}},
            ],
        }
        with tempfile.TemporaryDirectory(prefix="sc-release-route-") as directory:
            path = Path(directory) / "release-manifest-v3.json"
            path.write_text(json.dumps(document), encoding="utf-8")
            with mock.patch.object(validate_evidence, "run_checked", return_value=0) as run:
                with mock.patch.object(validate_evidence.json, "loads", return_value=document):
                    validate_evidence.load_release(path, "2" * 40, {"macos", "harmonyos"})
        self.assertEqual(str(ROOT / "tools/release_manifest_v3.py"), run.call_args.args[0][1])

    def test_regular_tool_identity_records_actual_sha_and_size(self) -> None:
        with tempfile.TemporaryDirectory(prefix="sc-inspector-tool-") as directory:
            tool = Path(directory) / "tool"
            tool.write_bytes(b"fixed tool bytes\n")
            tool.chmod(0o700)
            row = REINSPECTION._hash_regular("macos", "fixture", tool, executable=True)
        self.assertEqual(hashlib.sha256(b"fixed tool bytes\n").hexdigest(), row["sha256"])
        self.assertEqual(len(b"fixed tool bytes\n"), row["size"])
        self.assertEqual(str(tool), row["path"])

    def test_stapler_resolution_uses_fixed_xcrun_and_clean_environment(self) -> None:
        completed = subprocess.CompletedProcess(
            ["/usr/bin/xcrun", "--find", "stapler"], 0,
            stdout="/fixed/stapler\n", stderr="",
        )
        with mock.patch.object(REINSPECTION, "_hash_regular"):
            with mock.patch.object(REINSPECTION.subprocess, "run", return_value=completed) as run:
                self.assertEqual(Path("/fixed/stapler"), REINSPECTION._resolved_stapler())
        argv = run.call_args.args[0]
        environment = run.call_args.kwargs["env"]
        self.assertEqual(["/usr/bin/xcrun", "--find", "stapler"], argv)
        self.assertNotIn("PYTHONPATH", environment)
        self.assertNotIn("SC_DEVELOPER_DIR", environment)

    def test_evidence_producer_helper_returns_binding_or_explicit_blocked(self) -> None:
        completed = subprocess.run(
            [
                sys.executable,
                str(ROOT / "tools/gates/validate_evidence.py"),
                "inspector-binding",
                "--platform",
                "macos",
            ],
            check=False,
            capture_output=True,
            text=True,
            env={**os.environ, "PYTHONPATH": str(ROOT / "untrusted-python-path")},
        )
        self.assertIn(completed.returncode, {0, 75}, completed.stderr)
        if completed.returncode == 75:
            self.assertIn("inspector-binding-blocked", completed.stderr)
            return
        binding = json.loads(completed.stdout)
        self.assertEqual("macos", binding["platform"])
        self.assertRegex(binding["inspectorDigest"], r"^[0-9a-f]{64}$")
        rows = {row["id"]: row for row in binding["tools"]}
        self.assertEqual(
            {
                "codesign", "identity-checker", "python3-launcher", "python3-runtime",
                "spctl", "stapler", "xcrun",
            },
            set(rows),
        )
        self.assertEqual(
            "tools/check-mac-release-identities.sh", rows["identity-checker"]["path"]
        )
        for row in rows.values():
            self.assertRegex(row["sha256"], r"^[0-9a-f]{64}$")
            self.assertGreater(row["size"], 0)


class TypedIPadReleaseReinspectionTests(unittest.TestCase):
    def setUp(self) -> None:
        self.temporary = tempfile.TemporaryDirectory(prefix="sc-typed-reinspection-")
        self.root = Path(self.temporary.name)
        self.source_sha = "2" * 40
        self.release = self.root / "release-manifest-v3.json"
        self.release.write_bytes(b"verified release manifest\n")
        self.artifact = self.root / "Superconnect.Standard.msix"
        self.artifact.write_bytes(b"signed msix\n")
        self.signer = "a" * 64
        self.bundle = "Superconnect.Standard"
        self.version = "1.0.0"
        self.build = "1"

    def tearDown(self) -> None:
        self.temporary.cleanup()

    def context(self, platform: str, receipt: Path) -> object:
        return REINSPECTION.ReleaseArtifactContext(
            platform=platform, source_sha=self.source_sha,
            release_manifest=self.release, artifact=self.artifact,
            artifact_sha256=hashlib.sha256(self.artifact.read_bytes()).hexdigest(),
            signer_sha256=self.signer, bundle_id=self.bundle,
            version=self.version, build=self.build, release_build=self.build,
            roles=("receiver",), capabilities=("authenticated-records",),
            product_markers=("sc_%s_standard_composition_v1" % platform,),
            inspection_receipt=receipt,
        )

    def write_core_receipt(self, archive: Path, manifest: Path, receipt: Path) -> None:
        manifest_raw = b'{"schemaVersion":1}\n'
        manifest.write_bytes(manifest_raw)
        archive.write_bytes(b"core archive\n")
        input_keys = (
            "abiHeaderSha256", "abiIdentityHeaderSha256", "abiManifestConfigSha256",
            "abiManifestGeneratorSha256", "abiManifestSha256", "abiMarkerGeneratorSha256",
            "abiSurfaceSetSha256", "abiSymbolBaselineSha256", "buildInputToolSha256",
            "builderSha256", "cargoLockSha256", "cargoManifestSha256", "receiptToolSha256",
            "rustToolchainSha256", "toolchainLockSha256",
        )
        args = types.SimpleNamespace(
            target="aarch64-apple-ios", profile="ffi-release", variant="full",
            replace=False, require_clean=False, archive=archive,
            abi_manifest=manifest, output=receipt,
        )
        receipt.unlink(missing_ok=True)
        with mock.patch.object(CORE_RECEIPT, "validate_abi_manifest", return_value=({"symbols": []}, manifest_raw)), \
             mock.patch.object(CORE_RECEIPT, "source_identity", return_value={"gitSha": self.source_sha, "gitTree": "3" * 40, "dirty": False}), \
             mock.patch.object(CORE_RECEIPT, "current_build_input_identity", return_value="4" * 64), \
             mock.patch.object(CORE_RECEIPT, "expected_inputs", return_value={key: "5" * 64 for key in input_keys}), \
             mock.patch.object(CORE_RECEIPT, "verify_archive_marker"), \
             mock.patch.object(CORE_RECEIPT, "verify_archive_symbols", return_value=(1, "6" * 64)), \
             mock.patch.object(CORE_RECEIPT, "verify_archive_architecture"):
            CORE_RECEIPT.create(args)

    def test_ipados_descriptor_context_routes_script_and_binds_canonical_identity(self) -> None:
        receipt = self.root / "ipados-receipt.json"
        receipt.write_text(json.dumps({"signing": {"teamId": "ABCDE12345"}}), encoding="utf-8")
        base_draft = self.root / "base-draft.json"
        base_draft.write_bytes(b"base draft\n")
        extras_paths = {
            "base_draft": base_draft,
            "export_options": self.root / "ExportOptions.plist",
            "core_archive": self.root / "core.a",
            "core_receipt": self.root / "core-receipt.json",
            "core_abi_manifest": self.root / "core-abi.json",
            "commercial_archive": self.root / "commercial.a",
        }
        for path in extras_paths.values():
            path.write_bytes(path.name.encode("utf-8"))
        self.write_core_receipt(
            extras_paths["core_archive"], extras_paths["core_abi_manifest"],
            extras_paths["core_receipt"],
        )
        context = self.context("ipados", receipt)
        extras = REINSPECTION.IPadArtifactExtras(**extras_paths, team_id="ABCDE12345")
        digest = lambda path: hashlib.sha256(path.read_bytes()).hexdigest()
        core_abis = [{"target": "aarch64-apple-ios", "variant": "full", "identity": "a" * 16}]
        receipt_document = {
            "contract": {"name": "superconnect.ipados-release-inspection", "version": 1},
            "sourceGitSha": context.source_sha,
            "artifact": {
                "file": context.artifact.name, "kind": "file", "sha256": context.artifact_sha256,
                "bundleId": context.bundle_id, "version": context.version,
                "build": context.build, "releaseBuild": context.release_build,
            },
            "signing": {
                "scheme": "codesign", "certificateSha256": context.signer_sha256,
                "teamId": extras.team_id, "appleDistribution": True,
                "appStoreProfile": True, "getTaskAllow": False,
            },
            "product": {
                "edition": "standard", "roles": list(context.roles),
                "capabilities": list(context.capabilities),
                "productMarkers": list(context.product_markers), "coreAbis": core_abis,
            },
            "checks": {key: True for key in (
                "ipaMemberGraph", "signatureAndEntitlements", "distributionProfile",
                "arm64Executable", "canonicalCoreSymbols", "retiredProductTokensAbsent",
            )},
        }
        receipt.write_text(json.dumps(receipt_document, sort_keys=True, separators=(",", ":")) + "\n", encoding="utf-8")
        receipt_digest = digest(receipt)
        mac = self.root / "mac.app"
        mac.write_bytes(b"mac companion\n")
        mac_receipt = self.root / "mac-receipt.json"
        mac_receipt.write_bytes(b"mac receipt\n")
        ipad_artifact = {
            "name": "ipados-standard", "file": context.artifact.name, "kind": "file",
            "sha256": context.artifact_sha256, "platform": "ipados", "roles": list(context.roles),
            "edition": "standard", "bundleId": context.bundle_id, "version": context.version,
            "build": context.build, "releaseBuild": context.release_build,
            "capabilities": list(context.capabilities),
            "productMarkers": list(context.product_markers), "coreAbis": core_abis,
            "signing": {
                "scheme": "codesign", "certificateSha256": context.signer_sha256,
                "inspectionReceipt": receipt.name, "inspectionReceiptSha256": receipt_digest,
                "verified": True,
            },
        }
        observed = {
            "contract": {"name": "superconnect.release-manifest", "version": 3},
            "release": {
                "id": "fixture-ipados", "gitSha": context.source_sha, "dirty": False,
                "createdAtUtc": "2026-08-30T00:00:00Z", "version": context.version, "build": context.build,
            },
            "commercial": {
                "contractId": "SC-COMMERCIAL-OFFERINGS-v1", "edition": "standard",
                "storefront": "app-store", "platform": "ipados", "offerId": "supporter-6",
                "grant": "supporter", "salesModel": "one-time-digital-grant", "currency": "CNY",
                "priceMinor": 600, "priceObservationSha256": "b" * 64,
                "productId": "com.superconnect.commercial.supporter6.v1", "listingId": "fixture-ipados",
            },
            "compatibility": {
                "companionCompatibilityId": "sc-core1-frame1-auth1-record1-cap1", "coreAbi": 1,
                "secureConnection": "SC-SECURE-CONNECTION-v1",
                "protocol": {"frame": 1, "auth": "SC-AUTH-v1", "record": "SC-RECORD-v1", "capability": 1},
            },
            "artifacts": [
                {
                    "name": "ipados-standard", "file": context.artifact.name, "kind": "file",
                    "sha256": context.artifact_sha256, "platform": "ipados", "roles": ["receiver"],
                    "edition": "standard", "bundleId": context.bundle_id, "version": context.version,
                    "build": context.build, "releaseBuild": context.release_build,
                    "capabilities": list(context.capabilities), "productMarkers": list(context.product_markers),
                    "coreAbis": core_abis,
                    "signing": {
                        "scheme": "codesign", "certificateSha256": context.signer_sha256,
                        "inspectionReceipt": receipt.name, "inspectionReceiptSha256": receipt_digest,
                        "verified": True,
                    },
                },
                {
                    "name": "mac-standard", "file": mac.name, "kind": "file",
                    "sha256": hashlib.sha256(mac.read_bytes()).hexdigest(), "platform": "macos", "roles": ["sender"],
                    "edition": "standard", "bundleId": "com.superconnect.mac", "version": context.version,
                    "build": context.build, "releaseBuild": context.build,
                    "capabilities": ["authenticated-records"], "productMarkers": ["sc_mac_standard_composition_v1"],
                    "coreAbis": [
                        {"target": "aarch64-apple-darwin", "variant": "full", "identity": "b" * 16},
                        {"target": "x86_64-apple-darwin", "variant": "full", "identity": "c" * 16},
                    ],
                    "signing": {
                        "scheme": "codesign", "certificateSha256": "c" * 64,
                        "inspectionReceipt": mac_receipt.name,
                        "inspectionReceiptSha256": hashlib.sha256(mac_receipt.read_bytes()).hexdigest(),
                        "verified": True,
                    },
                },
            ],
        }
        self.release.write_text(
            json.dumps(observed, sort_keys=True, separators=(",", ":")) + "\n", encoding="utf-8"
        )
        calls = []

        def execute(argv, **_kwargs):
            calls.append((argv, _kwargs))
            output = argv[argv.index("--output") + 1]
            Path(output).write_text(
                json.dumps(observed, sort_keys=True, separators=(",", ":")) + "\n", encoding="utf-8"
            )
            output_digest = digest(Path(output))
            return subprocess.CompletedProcess(
                argv, 0,
                "ok: archive target aarch64-apple-ios (1 Apple objects)\n"
                "core-ffi-receipt-valid target=aarch64-apple-ios artifactSha256=%s\n"
                "release-manifest-v3-created release=fixture-ipados artifacts=2 sha256=%s\n"
                "ipados-release-manifest-v3-valid release=fixture-ipados artifacts=2 output=%s\n"
                "ipados_reinspection_valid_manifest=%s\n"
                % (digest(extras.core_archive), output_digest, output, output),
                "",
            )

        ambient = os.environ.get("PATH", "") + os.pathsep + "/ambient/untrusted"
        with mock.patch.dict(os.environ, {"PATH": ambient}, clear=False):
            with mock.patch.object(
                gate_ipados_signed_reinspection, "_verified_v3",
                side_effect=lambda path, _source: json.loads(path.read_text(encoding="utf-8")),
            ):
                code, actual = REINSPECTION.official_reinspect(
                    context, extras, command_executor=execute
                )
        self.assertEqual(0, code)
        REINSPECTION.require_reinspected_identity(
            "ipados", actual, {
                "sha256": context.artifact_sha256, "bundleId": self.bundle,
                "version": self.version, "build": self.build,
                "capabilities": list(context.capabilities),
                "productMarkers": list(context.product_markers),
                "roles": list(context.roles),
                "signing": {"certificateSha256": self.signer},
            }, extras=extras
        )
        self.assertTrue(calls[0][0][1].endswith("ipados/reinspect-app-store-artifact.sh"))
        self.assertIn("--export-options", calls[0][0])
        self.assertIn("--expected-team-id", calls[0][0])
        self.assertIn(str((ROOT / "tools").resolve()), calls[0][1]["env"]["PATH"])
        self.assertNotIn("/ambient/untrusted", calls[0][1]["env"]["PATH"])

        def noisy(argv, **_kwargs):
            output = argv[argv.index("--output") + 1]
            return subprocess.CompletedProcess(
                argv, 0, "ipados_reinspection_valid_manifest=%s\nnoise\n" % output, ""
            )

        with self.assertRaisesRegex(REINSPECTION.runner.GateContractError, "output:ipados"):
            REINSPECTION.official_reinspect(context, extras, command_executor=noisy)

    def test_ipados_descriptor_context_maps_real_camel_case_fields(self) -> None:
        receipt = self.root / "ipados-receipt.json"
        receipt.write_text(json.dumps({"signing": {"teamId": "ABCDE12345"}}), encoding="utf-8")
        fields = {
            "baseDraft": "base.json", "exportOptions": "export.plist",
            "coreArchive": "core.a", "coreReceipt": "core-receipt.json",
            "coreAbiManifest": "core-abi.json", "commercialArchive": "commercial.a",
        }
        refs = {}
        files = {}
        for index, (field, name) in enumerate(fields.items()):
            path = self.root / name
            path.write_bytes((field + "\n").encode())
            identifier = "ipados-extra-%d" % index
            refs[field] = {
                "id": identifier, "path": name,
                "sha256": hashlib.sha256(path.read_bytes()).hexdigest(),
            }
            files[identifier] = path
        descriptor = {
            "contract": gate_contract.ARTIFACT_CONTEXT_CONTRACT,
            "platform": "ipados", "sourceSha": self.source_sha,
            "releaseManifestSha256": hashlib.sha256(self.release.read_bytes()).hexdigest(),
            "artifactSha256": hashlib.sha256(self.artifact.read_bytes()).hexdigest(),
            "signerSha256": self.signer, "extras": {**refs, "teamId": "ABCDE12345"},
        }
        descriptor_path = self.root / "artifact-context-ipados.json"
        descriptor_path.write_text(json.dumps(descriptor), encoding="utf-8")
        files["artifact-context-ipados"] = descriptor_path
        document = {"files": [
            {"id": identifier, "path": path.name, "sha256": hashlib.sha256(path.read_bytes()).hexdigest()}
            for identifier, path in files.items()
        ], "metadata": {"artifactContexts": {"ipados": "artifact-context-ipados"}}}
        artifact = {
            "file": self.artifact.name, "kind": "file",
            "sha256": hashlib.sha256(self.artifact.read_bytes()).hexdigest(),
            "platform": "ipados", "bundleId": self.bundle, "version": self.version,
            "build": self.build, "releaseBuild": self.build, "roles": ["receiver"],
            "capabilities": ["authenticated-records"],
            "productMarkers": ["sc_ipados_standard_composition_v1"],
            "signing": {"certificateSha256": self.signer, "inspectionReceipt": receipt.name},
        }
        typed = validate_evidence.typed_platform_inputs(
            "ipados", document, files, self.release, artifact, self.source_sha, self.artifact
        )
        self.assertEqual("ABCDE12345", typed[1].team_id)
        self.assertEqual(self.root / "export.plist", typed[1].export_options)
        descriptor["extras"]["exportOptions"]["path"] = "other.plist"
        descriptor_path.write_text(json.dumps(descriptor), encoding="utf-8")
        with self.assertRaisesRegex(
            gate_contract.GateContractError,
            "signed.artifact-context.ipados.exportOptions:path",
        ):
            validate_evidence.typed_platform_inputs(
                "ipados", document, files, self.release, artifact, self.source_sha, self.artifact
            )


if __name__ == "__main__":
    unittest.main()
