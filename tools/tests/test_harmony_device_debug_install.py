#!/usr/bin/env python3
"""Failure-injection tests for the private Harmony debug-device installer."""

from __future__ import annotations

import hashlib
import json
import os
import shutil
import stat
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tools"))

from harmony_device_install import (  # noqa: E402
    InstallDependencies,
    InstallError,
    InstallRequest,
    install_harmony_device_debug,
)
from harmony_device_install.contracts import target_digest  # noqa: E402


TARGET = "fixture-target-private-123"
DEVICE_SECRET = "fixture-device-secret-never-publish"
SIGNER = "a" * 64


def sha(raw: bytes) -> str:
    return hashlib.sha256(raw).hexdigest()


class StaticArtifactVerifier:
    def verify(self, hap: Path, build: dict[str, object]) -> dict[str, object]:
        product = build["product"]
        signing = build["signing"]
        assert isinstance(product, dict) and isinstance(signing, dict)
        return {
            "identity": {
                "bundleId": product["bundleId"],
                "version": product["version"],
                "build": product["build"],
                "versionCode": product["versionCode"],
                "debug": True,
                "module": {
                    "name": "entry", "type": "entry",
                    "deviceTypes": ["phone", "tablet"],
                    "deliveryWithInstall": True,
                },
                "capabilities": [
                    "authenticated-records", "tcp-receiver", "udp-receiver",
                ],
                "productMarkers": ["sc_harmony_standard_composition_v1"],
                "coreAbiComposition": "VERIFIED",
                "sha256": sha(hap.read_bytes()),
                "signerSha256": signing["certificateSha256"],
            },
            "profile": {
                "bundleId": product["bundleId"],
                "certificateSha256": signing["certificateSha256"],
                "profileType": "debug",
                "status": "OFFICIAL_VERIFY_PROFILE_PASS",
            },
        }


class HarmonyDeviceDebugInstallTests(unittest.TestCase):
    def setUp(self) -> None:
        self.temporary = tempfile.TemporaryDirectory(prefix="sc-harmony-install-")
        self.root = Path(self.temporary.name)
        self.build = self.root / "build"
        self.build.mkdir(mode=0o700)
        self.output = self.root / "install-evidence"
        self.hdc_root = self.root / "fake-hdc"
        self.hdc_root.mkdir(mode=0o700)
        self.hdc = self.hdc_root / "hdc"
        self.mode = self.hdc_root / "mode"
        self.commands = self.hdc_root / "commands"
        self.installed = self.hdc_root / "installed"
        self.forwarded = self.hdc_root / "forwarded"
        self._write_fake_hdc()
        self._set_mode("ok")
        self.receipt = self._write_build()

    def tearDown(self) -> None:
        self.temporary.cleanup()

    def _set_mode(self, mode: str) -> None:
        self.mode.write_text(mode + "\n", encoding="utf-8")
        self.installed.unlink(missing_ok=True)
        self.forwarded.unlink(missing_ok=True)
        self.commands.unlink(missing_ok=True)

    def _write_fake_hdc(self) -> None:
        self.hdc.write_text(
            """#!/usr/bin/python3
import json, pathlib, sys
root=pathlib.Path(__file__).parent
mode=(root/'mode').read_text().strip()
args=sys.argv[1:]
with (root/'commands').open('a') as out: out.write(json.dumps(args,separators=(',',':'))+'\\n')
target='fixture-target-private-123'
secret='fixture-device-secret-never-publish'
if args == ['list','targets']:
    if mode == 'offline': print('[Empty]')
    elif mode == 'offline_selected': print(target)
    elif mode == 'multiple': print(target+'\\nother-target-private')
    elif mode == 'duplicate_selected': print(target+'\\n'+target)
    else: print(target)
    raise SystemExit(0)
if args[:2] != ['-t',target]: raise SystemExit(91)
op=args[2:]
if op == ['shell','echo','SC_SUPERCONNECT_HDC_READY_V1']:
    if mode == 'offline_selected': raise SystemExit(6)
    print('SC_SUPERCONNECT_HDC_READY_V1'); raise SystemExit(0)
if op == ['shell','bm','dump','-n','com.superconnect.pad']:
    after=(root/'installed').exists()
    if not after and mode == 'fresh': print('error: bundle not installed'); raise SystemExit(7)
    bundle='com.other.bundle' if after and mode == 'wrong_bundle' else 'com.superconnect.pad'
    version='9.9.9' if after and mode == 'wrong_version' else (
        '1.0.0' if after else ('2.0.0' if mode == 'newer_installed' else '0.2.0'))
    code=9999999 if after and mode == 'wrong_version' else (
        1000004 if after else (2000000 if mode == 'newer_installed' else 200000))
    signer=('b'*64) if after and mode == 'wrong_signer' else ('a'*64)
    value={'bundleName':bundle,'versionName':version,'versionCode':code,
           'appProvisionType':'debug','certificateSha256':signer,
           'deviceId': secret if mode == 'secret_leak' else 'redacted-by-installer'}
    if mode == 'text_shape':
        print('bundleName: '+bundle+'\\nversionName: '+version+'\\nversionCode: '+str(code)+
              '\\nappProvisionType: debug'); raise SystemExit(0)
    if mode == 'signer_unavailable': value.pop('certificateSha256')
    print(json.dumps(value,separators=(',',':'))); raise SystemExit(0)
if len(op) >= 3 and op[0] == 'install':
    if mode == 'install_fail': print('install failed '+secret+' '+target); raise SystemExit(8)
    (root/'installed').write_text('yes')
    print('[Info]App install msg:install bundle successfully. '+(secret if mode == 'secret_leak' else ''))
    raise SystemExit(0)
if op == ['shell','aa','start','-a','EntryAbility','-b','com.superconnect.pad']:
    if mode == 'launch_fail': print('launch failed '+secret); raise SystemExit(9)
    print('start ability successfully. '+(secret if mode == 'secret_leak' else ''))
    raise SystemExit(0)
if op == ['fport','tcp:8888','tcp:8888']:
    if mode == 'fport_fail': print(secret); raise SystemExit(10)
    (root/'forwarded').write_text('yes')
    print('Forwardport result:OK '+(secret if mode == 'secret_leak' else ''))
    raise SystemExit(0)
if op == ['fport','ls']:
    exists=(root/'forwarded').exists() or mode == 'existing_fport'
    if mode == 'fport_conflict': print(target+' tcp:8888 tcp:9999')
    elif mode == 'fport_missing' or not exists: print('no forwards')
    else: print(target+' tcp:8888 tcp:8888 '+(secret if mode == 'secret_leak' else ''))
    raise SystemExit(0)
if op == ['shell','netstat','-an']:
    if mode == 'listener_missing': print('tcp 0 0 0.0.0.0:9999 0.0.0.0:* LISTEN')
    else: print('tcp 0 0 0.0.0.0:8888 0.0.0.0:* LISTEN '+
                (secret if mode == 'secret_leak' else ''))
    raise SystemExit(0)
raise SystemExit(92)
""",
            encoding="utf-8",
        )
        self.hdc.chmod(0o700)

    def _write_build(self) -> Path:
        git_sha = subprocess.check_output(
            ["git", "-C", str(ROOT), "rev-parse", "HEAD"], text=True
        ).strip()
        git_tree = subprocess.check_output(
            ["git", "-C", str(ROOT), "rev-parse", "HEAD^{tree}"], text=True
        ).strip()
        builder = subprocess.check_output(
            ["git", "-C", str(ROOT), "show", git_sha + ":tools/build-harmony-device-debug.py"]
        )
        artifact = self.build / ("superconnect-standard-debug-" + git_sha[:12] + ".hap")
        artifact.write_bytes(b"signed-standard-core-debug-hap")
        log = self.build / "build.raw.log"
        log.write_text(
            "official-profile=OFFICIAL_VERIFY_PROFILE_PASS\n"
            "official-hap=OFFICIAL_VERIFY_APP_PASS\n"
            "composition=STANDARD_CORE_ABI_PASS\n",
            encoding="utf-8",
        )
        digest = "1" * 64
        receipt = {
            "contract": {
                "name": "superconnect.harmony-device-debug-build-receipt", "version": 1,
            },
            "classification": ["DEBUG_SIDELOAD_ONLY", "NOT_STORE_EVIDENCE"],
            "source": {
                "gitSha": git_sha, "gitTree": git_tree, "dirty": False,
                "checkout": "DETACHED_EXACT_SHA",
            },
            "product": {
                "edition": "standard", "bundleId": "com.superconnect.pad",
                "version": "1.0.0", "build": "2", "versionCode": "1000004",
                "buildMode": "debug", "moduleDebug": True, "module": "entry",
                "deviceTypes": ["phone", "tablet"], "roles": ["receiver", "sender"],
                "productMarkers": ["sc_harmony_standard_composition_v1"],
            },
            "dependencies": {
                "source": "LOCAL_CANONICAL_CACHE_COPY", "treeSha256": digest,
                "fileCount": 1, "entryCount": 1, "rootLockSha256": digest,
                "entryLockSha256": digest, "status": "STAGED_AND_LOCK_BOUND",
            },
            "core": {
                "archiveSha256": digest, "abiManifestSha256": digest,
                "receiptSha256": digest, "receiptStatus": "VERIFIED",
                "sourceGitSha": git_sha, "target": "aarch64-unknown-linux-ohos",
                "profile": "ffi-release", "variant": "full",
            },
            "commercial": {
                "archiveFile": "libsuperconnect_commercial.a",
                "archiveSha256": digest, "archiveSize": 25,
                "coreSymbolLeak": False,
                "inputs": {
                    "buildScriptSha256": sha((ROOT / "tools/build-commercial-ffi.sh").read_bytes()),
                    "cargoLockSha256": sha((ROOT / "commercial/rust/Cargo.lock").read_bytes()),
                    "cargoManifestSha256": sha((ROOT / "commercial/rust/Cargo.toml").read_bytes()),
                    "publicHeaderSha256": sha((ROOT / "commercial/include/superconnect_commercial.h").read_bytes()),
                    "rustToolchainSha256": sha((ROOT / "rust-toolchain.toml").read_bytes()),
                },
                "profile": "ffi-release", "receiptStatus": "VERIFIED",
                "sourceGitSha": git_sha, "sourceGitTree": git_tree,
                "symbolToolSha256": digest, "target": "aarch64-unknown-linux-ohos",
                "verifySymbol": "sc_commercial_grant_verify_v1",
            },
            "signing": {
                "scheme": "HarmonyOS-debug", "certificateSha256": SIGNER,
                "profileSha256": "2" * 64,
                "profileStatus": "OFFICIAL_VERIFY_PROFILE_PASS",
                "artifactStatus": "OFFICIAL_VERIFY_APP_PASS",
            },
            "artifact": {
                "file": artifact.name, "sha256": sha(artifact.read_bytes()),
                "size": artifact.stat().st_size, "composition": "STANDARD_CORE_ABI_PASS",
                "hvigorOutputSet": {
                    "signedFile": "superconnect-standard.hap",
                    "signedSha256": sha(artifact.read_bytes()),
                    "unsignedCompanion": {
                        "file": "superconnect-standard-unsigned.hap", "sha256": "3" * 64,
                        "size": 12, "status": "ACCOUNTED_NOT_PUBLISHED",
                    },
                },
            },
            "tools": {
                "builderSha256": sha(builder), "hvigorSha256": digest,
                "nodeSha256": digest, "javaSha256": digest,
                "provisionVerifierSha256": digest, "hapVerifierSha256": digest,
                "llvmNmSha256": digest, "commercialLlvmNmSha256": digest,
            },
            "log": {
                "file": log.name, "sha256": sha(log.read_bytes()),
                "privacy": "PRIVATE_VALUES_AND_PATHS_REDACTED",
            },
            "createdAtUtc": "2026-08-24T00:00:00Z",
        }
        path = self.build / "build-receipt-v1.json"
        path.write_text(
            json.dumps(receipt, ensure_ascii=True, allow_nan=False, sort_keys=True,
                       separators=(",", ":")) + "\n",
            encoding="utf-8",
        )
        return path

    def _install(self, *, allow_downgrade: bool = False) -> dict[str, object]:
        return install_harmony_device_debug(
            ROOT,
            InstallRequest(
                build_receipt=self.receipt, target=TARGET, output_dir=self.output,
                deveco=self.root / "unused-deveco", allow_downgrade=allow_downgrade,
            ),
            InstallDependencies(
                artifact_verifier=StaticArtifactVerifier(), hdc_path=self.hdc,
            ),
        )

    def test_success_is_private_bound_and_not_casting_evidence(self) -> None:
        result = self._install()
        self.assertEqual("DEVICE_INSTALL_AND_LAUNCH_PASS", result["status"])
        self.assertEqual(
            ["DEBUG_SIDELOAD_ONLY", "NOT_STORE_EVIDENCE", "NOT_CASTING_EVIDENCE"],
            result["classification"],
        )
        self.assertNotIn(TARGET, json.dumps(result))
        self.assertEqual("MATCHED", result["device"]["signerStatus"])
        self.assertEqual(0o700, stat.S_IMODE(self.output.stat().st_mode))
        self.assertEqual(
            {"device-install-receipt-v1.json", "device-install.raw.log"},
            {path.name for path in self.output.iterdir()},
        )
        published = b"".join(path.read_bytes() for path in self.output.iterdir())
        self.assertNotIn(TARGET.encode(), published)
        self.assertNotIn(DEVICE_SECRET.encode(), published)
        commands = [json.loads(line) for line in self.commands.read_text().splitlines()]
        install = next(args for args in commands if "install" in args)
        self.assertIn("-r", install)
        self.assertNotIn("-d", install)

    def test_explicit_downgrade_is_marked_and_adds_only_d_flag(self) -> None:
        self._set_mode("newer_installed")
        result = self._install(allow_downgrade=True)
        self.assertTrue(result["operation"]["downgradeAuthorized"])
        commands = [json.loads(line) for line in self.commands.read_text().splitlines()]
        install = next(args for args in commands if "install" in args)
        self.assertEqual(["install", "-r", "-d"], install[2:5])

    def test_newer_installed_version_requires_explicit_downgrade_authority(self) -> None:
        self._set_mode("newer_installed")
        with self.assertRaisesRegex(InstallError, "downgrade-not-authorized"):
            self._install()
        commands = [json.loads(line) for line in self.commands.read_text().splitlines()]
        self.assertFalse(any("install" in args for args in commands))

    def test_other_connected_targets_do_not_make_explicit_selection_ambiguous(self) -> None:
        self._set_mode("multiple")
        self.assertEqual("DEVICE_INSTALL_AND_LAUNCH_PASS", self._install()["status"])

    def test_target_digest_is_stable_cross_run_and_separates_targets(self) -> None:
        expected = hashlib.sha256(
            b"superconnect-harmony-target-v1\0" + TARGET.encode("utf-8")
        ).hexdigest()
        self.assertEqual(expected, target_digest(TARGET))
        self.assertEqual(target_digest(TARGET), target_digest(TARGET))
        self.assertNotEqual(target_digest(TARGET), target_digest("another-target"))
        self.assertNotIn(TARGET, target_digest(TARGET))

    def test_fresh_install_records_absent_previous_state(self) -> None:
        self._set_mode("fresh")
        result = self._install()
        self.assertEqual({"status": "ABSENT"}, result["device"]["previous"])

    def test_existing_exact_forward_is_reused_idempotently(self) -> None:
        self._set_mode("existing_fport")
        result = self._install()
        self.assertEqual("REUSED_EXISTING", result["operation"]["fport"])
        commands = [json.loads(line) for line in self.commands.read_text().splitlines()]
        self.assertNotIn(["-t", TARGET, "fport", "tcp:8888", "tcp:8888"], commands)

    def test_realistic_text_dump_without_signer_is_honest(self) -> None:
        self._set_mode("text_shape")
        result = self._install()
        self.assertEqual("NOT_OBSERVED", result["device"]["signerStatus"])

    def test_offline_multiple_and_hdc_phase_failures_fail_closed(self) -> None:
        for mode, code in (
            ("offline", "target-offline"), ("offline_selected", "target-offline"),
            ("duplicate_selected", "target-not-unique"),
            ("install_fail", "install-failed"), ("launch_fail", "launch-failed"),
            ("fport_fail", "fport-add-failed"), ("fport_missing", "fport-binding"),
            ("fport_conflict", "fport-conflict"),
            ("listener_missing", "listener-not-ready"),
        ):
            with self.subTest(mode=mode):
                self._set_mode(mode)
                self.output = self.root / ("out-" + mode)
                with self.assertRaisesRegex(InstallError, code):
                    self._install()
                self.assertFalse(self.output.exists())

    def test_wrong_installed_identity_or_signer_fails_closed(self) -> None:
        for mode, code in (
            ("wrong_bundle", "installed-bundle"),
            ("wrong_version", "installed-version"),
            ("wrong_signer", "installed-signer"),
        ):
            with self.subTest(mode=mode):
                self._set_mode(mode)
                self.output = self.root / ("out-" + mode)
                with self.assertRaisesRegex(InstallError, code):
                    self._install()

    def test_artifact_log_receipt_tamper_and_symlinks_are_rejected(self) -> None:
        for index, mutation in enumerate(("artifact", "log", "receipt", "hap-symlink")):
            with self.subTest(mutation=mutation):
                clone = self.root / ("build-" + str(index))
                shutil.copytree(self.build, clone)
                receipt = clone / "build-receipt-v1.json"
                if mutation == "artifact":
                    next(clone.glob("*.hap")).write_bytes(b"tampered")
                elif mutation == "log":
                    (clone / "build.raw.log").write_text("tampered", encoding="utf-8")
                elif mutation == "receipt":
                    receipt.write_text(receipt.read_text() + " ", encoding="utf-8")
                else:
                    hap = next(clone.glob("*.hap"))
                    real = clone / "outside.hap"
                    hap.rename(real)
                    hap.symlink_to(real)
                self.receipt = receipt
                self.output = self.root / ("tamper-out-" + str(index))
                with self.assertRaises(InstallError):
                    self._install()

    def test_declared_source_mode_official_and_composition_bindings_are_rechecked(self) -> None:
        mutations = (
            (("classification",), ["DEBUG_SIDELOAD_ONLY"]),
            (("source", "dirty"), True),
            (("product", "buildMode"), "release"),
            (("core", "receiptStatus"), "UNVERIFIED"),
            (("commercial", "receiptStatus"), "UNVERIFIED"),
            (("commercial", "coreSymbolLeak"), True),
            (("commercial", "sourceGitTree"), "4" * 40),
            (("commercial", "verifySymbol"), "sc_wrong_verify_v1"),
            (("commercial", "inputs", "cargoManifestSha256"), "4" * 64),
            (("tools", "commercialLlvmNmSha256"), "5" * 64),
            (("signing", "profileStatus"), "CLAIM_ONLY"),
            (("artifact", "composition"), "UNKNOWN"),
            (("log", "privacy"), "UNKNOWN"),
        )
        for index, (path, replacement) in enumerate(mutations):
            with self.subTest(path=path):
                clone = self.root / ("binding-" + str(index))
                shutil.copytree(self.build, clone)
                receipt = clone / "build-receipt-v1.json"
                value = json.loads(receipt.read_text(encoding="utf-8"))
                owner = value
                for field in path[:-1]:
                    owner = owner[field]
                owner[path[-1]] = replacement
                receipt.write_text(
                    json.dumps(value, sort_keys=True, separators=(",", ":")) + "\n",
                    encoding="utf-8",
                )
                self.receipt = receipt
                self.output = self.root / ("binding-out-" + str(index))
                with self.assertRaises(InstallError):
                    self._install()

    def test_receipt_symlink_and_existing_output_are_rejected(self) -> None:
        link_root = self.root / "receipt-link"
        link_root.mkdir()
        link = link_root / "build-receipt-v1.json"
        link.symlink_to(self.receipt)
        self.receipt = link
        with self.assertRaisesRegex(InstallError, "build-receipt-file"):
            self._install()
        self.receipt = self.build / "build-receipt-v1.json"
        self.output.mkdir()
        marker = self.output / "owned"
        marker.write_text("keep", encoding="utf-8")
        with self.assertRaisesRegex(InstallError, "output-must-be-new"):
            self._install()
        self.assertEqual("keep", marker.read_text(encoding="utf-8"))

    def test_device_output_secrets_are_never_persisted(self) -> None:
        self._set_mode("secret_leak")
        self._install()
        published = b"".join(path.read_bytes() for path in self.output.iterdir())
        self.assertNotIn(TARGET.encode(), published)
        self.assertNotIn(DEVICE_SECRET.encode(), published)


if __name__ == "__main__":
    unittest.main()
