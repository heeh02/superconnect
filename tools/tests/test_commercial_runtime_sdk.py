"""Dependency pin and native package input checks; no payment/deployment claims."""

import importlib.util
import json
import os
from pathlib import Path
import plistlib
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[2]
SPEC = importlib.util.spec_from_file_location("sdk_builder", ROOT / "tools/commercial_runtime_sdk.py")
SDK = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(SDK)


class SdkDependencyTests(unittest.TestCase):
    def setUp(self):
        self.directory = tempfile.TemporaryDirectory(prefix="sc-sdk-source-test-")
        self.addCleanup(self.directory.cleanup)
        self.source = Path(self.directory.name)
        self.header = self.source / "include/sdk.h"
        self.header.parent.mkdir()
        self.header.write_text("void fixture(void);\n")
        (self.source / "Cargo.lock").write_text("version = 4\n")
        self.git("init", "-q")
        self.git("add", ".")
        self.git("-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid",
                 "commit", "-qm", "test input")
        self.pin = {"sourceGitSha": self.git("rev-parse", "HEAD"),
                    "sourceTreeSha": self.git("rev-parse", "HEAD^{tree}"),
                    "headerPath": "include/sdk.h", "headerSha256": SDK.sha256(self.header),
                    "cargoLockSha256": SDK.sha256(self.source / "Cargo.lock")}

    def git(self, *arguments):
        return subprocess.check_output(["git", "-C", str(self.source), *arguments],
                                       text=True).strip()

    def test_clean_pinned_checkout_is_accepted(self):
        SDK.validate_source(self.source, self.pin, self.header)

    def test_source_revision_and_dirty_edits_are_rejected(self):
        with self.assertRaisesRegex(ValueError, "source-sha"):
            SDK.validate_source(self.source, dict(self.pin, sourceGitSha="0" * 40), self.header)
        with self.assertRaisesRegex(ValueError, "source-tree-sha"):
            SDK.validate_source(self.source, dict(self.pin, sourceTreeSha="0" * 40), self.header)
        (self.source / "Cargo.lock").write_text("version = 3\n")
        with self.assertRaisesRegex(ValueError, "source-not-clean"):
            SDK.validate_source(self.source, self.pin, self.header)

    def test_wrong_exported_header_and_lock_digest_are_rejected(self):
        with self.assertRaisesRegex(ValueError, "source-input-hash"):
            SDK.validate_source(self.source, dict(self.pin, headerSha256="0" * 64), self.header)
        with self.assertRaisesRegex(ValueError, "source-input-hash"):
            SDK.validate_source(self.source, dict(self.pin, cargoLockSha256="0" * 64), self.header)

    def test_checked_in_header_matches_upstream_pin(self):
        pin = json.loads(SDK.PIN.read_text())
        self.assertEqual(SDK.sha256(SDK.HEADER), pin["headerSha256"])
        self.assertEqual(pin["abiVersion"], 1)
        self.assertEqual(pin["sourceGitSha"], "86b7705f12707df4830b08c85f523069268a0bd6")
        self.assertEqual(pin["sourceTreeSha"], "46b49b95f438c05391f311ce3d0abe04fec88355")
        self.assertEqual(pin["runtimeContract"], "COMMERCIAL-RUNTIME-v1")
        self.assertEqual(pin["runtimeContractsBySdk"]["1.3.0"], "COMMERCIAL-RUNTIME-v3")
        self.assertEqual(pin["storeContract"], "COMMERCIAL-RUNTIME-v3")
        self.assertEqual(pin["directionLicenseContract"], "SC-LICENSE-v2")
        self.assertEqual(pin["directionSdkVersion"], "1.3.0")
        self.assertIn("sc_commercial_client_verify_cached_license_v2",
                      pin["requiredFunctions"])
        self.assertTrue(set(pin["requiredFunctions"]).issubset(pin["publicFunctions"]))

    def test_macos_c_dependencies_match_the_product_minimum(self):
        info = plistlib.loads((ROOT / "mac/app/Info.plist").read_bytes())
        self.assertEqual(SDK.macos_environment(), {
            "MACOSX_DEPLOYMENT_TARGET": info["LSMinimumSystemVersion"],
        })

    def test_android_c_dependencies_match_the_native_product_minimum(self):
        self.assertEqual(SDK.android_minimum_api(), 24)

    def test_universal_package_keeps_both_target_archive_identities(self):
        archive = self.source / "combined.a"
        archive.write_bytes(b"test combined archive")
        common = {"sourceGitSha": self.pin["sourceGitSha"], "abiVersion": 1,
                  "cargoLockSha256": "c" * 64, "header": {"sha256": "d" * 64},
                  "macosDeploymentTarget": "14.0"}
        components = [dict(common, target=target, archive={"sha256": str(index) * 64})
                      for index, target in enumerate(SDK.MAC_TARGETS)]
        receipt = SDK.universal_metadata(components, archive)
        self.assertEqual(receipt["target"], "apple-universal")
        self.assertEqual([item["target"] for item in receipt["components"]], list(SDK.MAC_TARGETS))
        self.assertEqual(receipt["archive"]["sha256"], SDK.sha256(archive))
        components[1]["sourceGitSha"] = "0" * 40
        with self.assertRaisesRegex(ValueError, "universal-component-mismatch"):
            SDK.universal_metadata(components, archive)

    def test_android_requires_the_existing_pinned_ndk(self):
        ndk = self.source / "ndk"
        ndk.mkdir()
        (ndk / "source.properties").write_text("Pkg.Revision = 27.1.12297006\n")
        with self.assertRaisesRegex(ValueError, "ndk-version"):
            SDK.android_environment(ndk, "27.2.12479018")

    @unittest.skipUnless(sys.platform == "darwin", "requires Apple archive tools")
    def test_universal_packaging_runs_real_lipo_and_preserves_both_slices(self):
        def component(source, target, destination, ndk):
            (destination / "lib").mkdir(parents=True)
            obj = destination / "fixture.o"
            subprocess.run(["/usr/bin/clang", "-target", target, "-x", "c", "-c", "-",
                            "-o", str(obj)], input=b"int sdk_fixture(void) { return 1; }", check=True)
            archive = destination / "lib/libcommercial_sdk_ffi.a"
            subprocess.run(["/usr/bin/ar", "rcs", str(archive), str(obj)], check=True)
            receipt = {"target": target, "sourceGitSha": self.pin["sourceGitSha"],
                       "abiVersion": 1, "cargoLockSha256": "c" * 64,
                       "header": {"sha256": SDK.sha256(SDK.HEADER)},
                       "macosDeploymentTarget": "14.0",
                       "archive": {"sha256": SDK.sha256(archive), "size": archive.stat().st_size}}
            (destination / "build.json").write_text(json.dumps(receipt))

        destination = self.source / "universal"
        with mock.patch.object(SDK, "build", side_effect=component):
            SDK.build_universal(self.source, destination)
        archive = destination / "lib/libcommercial_sdk_ffi.a"
        for architecture in ("arm64", "x86_64"):
            subprocess.run(
                ["/usr/bin/lipo", str(archive), "-verify_arch", architecture],
                check=True,
            )
        self.assertEqual((destination / "include/commercial_sdk.h").read_bytes(), SDK.HEADER.read_bytes())
        receipt = json.loads((destination / "build.json").read_text())
        self.assertEqual(receipt["archive"]["sha256"], SDK.sha256(archive))
        self.assertEqual([item["target"] for item in receipt["components"]], list(SDK.MAC_TARGETS))

    def test_real_cli_rejects_wrong_source_before_building(self):
        environment = os.environ.copy()
        environment.pop("PYTHONPATH", None)
        result = subprocess.run(
            ["bash", str(ROOT / "tools/build-commercial-runtime-sdk.sh"),
             "--source", str(self.source), "--target", "aarch64-apple-darwin",
             "--output", str(self.source / "output")],
            capture_output=True, text=True, env=environment)
        self.assertEqual(result.returncode, 1)
        self.assertIn("source-sha", result.stderr)
        self.assertFalse((self.source / "output").exists())


class SdkPackageInspectionTests(unittest.TestCase):
    def setUp(self):
        self.directory = tempfile.TemporaryDirectory(prefix="sc-sdk-package-test-")
        self.addCleanup(self.directory.cleanup)
        self.root = Path(self.directory.name)
        self.packages = self.root / "packages"
        self.package = self.packages / "fixture-target"
        (self.package / "include").mkdir(parents=True)
        (self.package / "lib").mkdir()
        self.functions = [
            "sc_commercial_client_perform_v1",
            "sc_commercial_client_accept_store_submission_v1",
            "sc_commercial_client_accept_store_finish_report_v1",
            "sc_commercial_device_proof_signing_message_v1",
            "sc_commercial_client_verify_cached_license_v2",
        ]
        self.header = self.package / "include/commercial_sdk.h"
        self.header.write_text("\n".join(f"int {name}(void);" for name in self.functions) + "\n")
        self.archive = self.package / "lib/libcommercial_sdk_ffi.a"
        self.archive.write_bytes(b"fixture archive")
        self.pin = {
            "contract": "superconnect.commercial-runtime-sdk-source.v2",
            "sourceGitSha": "a" * 40,
            "sourceTreeSha": "1" * 40,
            "authorityGitSha": "2" * 40,
            "authorityTreeSha": "3" * 40,
            "package": "commercial-sdk-ffi",
            "abiVersion": 1,
            "headerPath": "crates/commercial-sdk-ffi/include/commercial_sdk.h",
            "headerSha256": SDK.sha256(self.header),
            "cargoLockSha256": "b" * 64,
            "directionContractPath": "contracts/superconnect-direction-entitlement-v2.json",
            "directionContractSha256": "c" * 64,
            "packageEvidencePath": "evidence/superconnect-direction-sdk-v2-package-20260914.json",
            "packageEvidenceSha256": "e" * 64,
            "inspectionReceiptSha256": "d" * 64,
            "packageContract": "COMMERCIAL-NATIVE-SDK-PACKAGE-v1",
            "runtimeContract": "COMMERCIAL-RUNTIME-v1",
            "runtimeContractsBySdk": {
                "1.0.0": "COMMERCIAL-RUNTIME-v1",
                "1.1.0": "COMMERCIAL-RUNTIME-v2",
                "1.2.0": "COMMERCIAL-RUNTIME-v3",
                "1.3.0": "COMMERCIAL-RUNTIME-v3",
            },
            "storeContract": "COMMERCIAL-RUNTIME-v3",
            "directionLicenseContract": "SC-LICENSE-v2",
            "directionSdkVersion": "1.3.0",
            "requiredFunctions": self.functions,
            "publicFunctions": self.functions,
            "operatorConfigContract": "COMMERCIAL-SDK-C-v1",
        }
        self.build = {
            "contract": self.pin["packageContract"],
            "source": {
                "gitSha": self.pin["sourceGitSha"],
                "cargoLockSha256": self.pin["cargoLockSha256"],
                "headerSha256": self.pin["headerSha256"],
                "clean": True,
            },
            "abi": {
                "version": 1,
                "runtimeContract": self.pin["runtimeContract"],
                "runtimeContractsBySdk": self.pin["runtimeContractsBySdk"],
                "storeContract": self.pin["storeContract"],
                "directionLicenseContract": self.pin["directionLicenseContract"],
                "directionSdkVersion": self.pin["directionSdkVersion"],
                "requiredFunctions": self.functions,
            },
            "target": "fixture-triple",
            "macosMinimum": None,
            "iosMinimum": None,
            "toolchain": {"rustc": "fixture", "cargo": "fixture", "installedTargets": []},
            "nativeTools": {},
            "archive": {
                "path": "lib/libcommercial_sdk_ffi.a",
                "sha256": SDK.sha256(self.archive),
                "size": self.archive.stat().st_size,
            },
            "header": {
                "path": "include/commercial_sdk.h",
                "sha256": SDK.sha256(self.header),
                "size": self.header.stat().st_size,
            },
            "components": [{
                "target": "fixture-triple",
                "archive": {
                    "path": "libcommercial_sdk_ffi.a",
                    "sha256": SDK.sha256(self.archive),
                    "size": self.archive.stat().st_size,
                },
            }],
        }
        self.symbol_tool = self.root / "fixture-nm"
        self.symbol_tool.write_text(
            "#!/bin/sh\n" + "\n".join(f"echo '000 T {name}'" for name in self.functions) + "\n"
        )
        self.symbol_tool.chmod(0o755)
        self.write_build_and_manifest()

    def write_build_and_manifest(self):
        build_path = self.package / "build.json"
        build_path.write_text(json.dumps(self.build, indent=2) + "\n")
        self.package_set = {
            "contract": "superconnect.commercial-runtime-sdk-package-set.v2",
            "source": self.build["source"],
            "abi": self.build["abi"],
            "operatorConfig": {
                "contract": self.pin["operatorConfigContract"],
                "requiredFields": [
                    "contract", "serviceOrigin", "applicationId", "clientTargetId",
                    "environment", "sdk", "trustedHostedFlowOrigins", "licenseV2Trust",
                ],
                "missingOrInvalid": "fail-locked",
                "injectedFields": ["device"],
                "forbiddenStaticFields": ["device"],
            },
            "packages": [{
                "id": "fixture-target",
                "platform": "fixture",
                "adoption": "IMPLEMENT",
                "target": self.build["target"],
                "buildJson": {
                    "sha256": SDK.sha256(build_path),
                    "size": build_path.stat().st_size,
                },
                "archive": self.build["archive"],
                "header": self.build["header"],
                "macosMinimum": None,
                "iosMinimum": None,
                "components": self.build["components"],
                "requiredNativeToolFields": [],
                "nativeToolValues": {},
            }],
        }

    def inspect(self):
        return SDK.inspect_package_set(
            self.packages, self.pin, self.package_set, self.symbol_tool
        )

    def test_package_set_inspects_metadata_bytes_and_symbols(self):
        receipt = self.inspect()
        self.assertEqual(receipt["contract"],
                         "superconnect.commercial-runtime-sdk-package-inspection.v1")
        self.assertEqual(receipt["sourceGitSha"], self.pin["sourceGitSha"])
        self.assertEqual(receipt["operatorConfigContract"], "COMMERCIAL-SDK-C-v1")
        self.assertEqual(receipt["selectedRuntimeContract"], "COMMERCIAL-RUNTIME-v3")
        self.assertEqual(receipt["directionLicenseContract"], "SC-LICENSE-v2")
        self.assertEqual(receipt["packages"][0]["id"], "fixture-target")
        self.assertEqual(receipt["packages"][0]["symbols"], self.functions)

    def test_archive_tamper_is_rejected(self):
        self.archive.write_bytes(b"tampered archive")
        with self.assertRaisesRegex(ValueError, "package-archive"):
            self.inspect()

    def test_store_contract_drift_is_rejected(self):
        self.build["abi"]["storeContract"] = "COMMERCIAL-RUNTIME-v2"
        self.write_build_and_manifest()
        self.package_set["abi"]["storeContract"] = self.pin["storeContract"]
        with self.assertRaisesRegex(ValueError, "package-abi"):
            self.inspect()

    def test_required_symbol_must_be_defined(self):
        self.symbol_tool.write_text("#!/bin/sh\necho '000 T sc_commercial_client_perform_v1'\n")
        self.symbol_tool.chmod(0o755)
        with self.assertRaisesRegex(ValueError, "package-symbol-missing"):
            self.inspect()

    def test_required_symbol_count_matches_architecture_components(self):
        with self.symbol_tool.open("a") as output:
            output.write(f"echo '001 T {self.functions[0]}'\n")
        with self.assertRaisesRegex(ValueError, "package-symbol-count"):
            self.inspect()

    def test_universal_symbols_are_checked_per_architecture(self):
        self.build["target"] = "apple-universal"
        self.build["components"] = [
            {"target": target, "archive": self.build["archive"]}
            for target in ("aarch64-apple-darwin", "x86_64-apple-darwin")
        ]
        self.write_build_and_manifest()
        rows = "\n".join(
            f"echo '000 T {name}'; echo '001 T {name}'" for name in self.functions
        )
        self.symbol_tool.write_text(
            "#!/bin/sh\ncase \"$*\" in *--arch=x86_64*) exit 0;; esac\n" + rows + "\n"
        )
        self.symbol_tool.chmod(0o755)
        with self.assertRaisesRegex(ValueError, "package-symbol-count.*aarch64-apple-darwin"):
            self.inspect()

    def test_package_paths_cannot_escape(self):
        self.build["archive"]["path"] = "../outside.a"
        self.write_build_and_manifest()
        with self.assertRaisesRegex(ValueError, "package-path"):
            self.inspect()

    def test_checked_in_package_set_freezes_only_current_mac_android_slice(self):
        pin = json.loads(SDK.PIN.read_text())
        package_set = json.loads(SDK.PACKAGE_SET.read_text())
        self.assertEqual(package_set["source"]["gitSha"], pin["sourceGitSha"])
        self.assertEqual(package_set["abi"]["requiredFunctions"], pin["requiredFunctions"])
        decisions = {item["platform"]: item["adoption"] for item in package_set["packages"]}
        self.assertEqual(decisions, {
            "macos": "IMPLEMENT",
            "android": "IMPLEMENT",
        })


if __name__ == "__main__":
    unittest.main()
