#!/usr/bin/env python3
"""End-to-end local-bound Harmony release orchestrator fixture."""

from __future__ import annotations

import base64
import hashlib
import json
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tools"))

from harmony_device_debug.contracts import canonical as debug_canonical  # noqa: E402
from harmony_release_build.contracts import (  # noqa: E402
    BuildRequest, ReleaseBuildBlocked, ReleaseBuildError,
)
from harmony_release_build.materials import close_material as real_close_material  # noqa: E402
from harmony_release_build import orchestrator as release_orchestrator  # noqa: E402
from harmony_release_build.orchestrator import BuildDependencies, build_harmony_release  # noqa: E402
from harmony_release_build.secretio import SecretPair  # noqa: E402
from harmony_release_artifact import HarmonyReleaseArtifactError  # noqa: E402
from harmony_release_signing_profile import SigningProfileError  # noqa: E402


FIXTURE = ROOT / "tools/tests/fixtures/harmony-profile/app-gallery-release-verified.json"
NOW = 2_000_000_000


class StaticProfileVerifier:
    def __init__(self, evidence):
        self.evidence = evidence

    def verify(self, _profile):
        return json.loads(json.dumps(self.evidence))


class StaticPkcs12Verifier:
    def __init__(self, leaf):
        self.leaf = leaf

    def verify_bytes(self, _store, _alias, _store_secret, _key_secret):
        return self.leaf


class StaticArtifactVerifier:
    def __init__(self):
        self.calls = 0

    def verify(self, artifact, _tools, **expected):
        self.calls += 1
        raw = artifact.read_bytes()
        return {
            "sha256": hashlib.sha256(raw).hexdigest(),
            "signerSha256": expected["expected_leaf"],
            "embeddedProfileSha256": expected["expected_profile_sha256"],
            "embeddedProfileSemanticSha256": expected["expected_profile_semantic_sha256"],
            "bundleId": "com.superconnect.pad", "version": "1.0.0", "build": "1",
        }


class HarmonyAppStoreBuilderFixtureTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory(prefix="sc-harmony-release-builder-")
        self.root = Path(self.temporary.name).resolve()
        self.repo = self.root / "repo"
        self.repo.mkdir()
        self.mode = self.root / "mode"
        self.mode.write_text("normal", encoding="utf-8")
        self.evidence = json.loads(FIXTURE.read_text(encoding="utf-8"))
        pem = self.evidence["content"]["bundle-info"]["distribution-certificate"]
        body = "".join(line for line in pem.splitlines() if not line.startswith("-----"))
        self.leaf = hashlib.sha256(base64.b64decode(body, validate=True)).hexdigest()
        self._write_source()
        self._git_commit()
        self.cache, self.hvigor_cache = self._write_caches()
        self.deveco = self._write_deveco()
        self.materials = self.root / "materials"
        self.materials.mkdir(mode=0o700)
        self.certificate = self.materials / "release.cer"
        self.provision = self.materials / "release.p7b"
        self.store = self.materials / "release.p12"
        self.certificate.write_text(pem, encoding="ascii")
        self.provision.write_bytes(b"profile fixture")
        self.store.write_bytes(b"store fixture")
        self.provision.chmod(0o600)
        self.store.chmod(0o600)
        self.output_parent = self.root / "output"
        self.output_parent.mkdir(mode=0o700)
        self.output = self.output_parent / "release-dossier"
        self.fake_bin = self.root / "bin"
        self.rustup_home = self.root / "rustup-home"
        self.rustup_home.mkdir()
        self._executable(
            self.fake_bin / "rustup",
            "#!/bin/sh\n[ \"$1 $2\" = \"show home\" ] || exit 1\nprintf '%s\\n' "
            + repr(str(self.rustup_home)) + "\n",
        )
        self.artifact_verifier = StaticArtifactVerifier()
        self.store_secret = bytearray(b"store-secret-never-log")
        self.key_secret = bytearray(b"key-secret-never-log")

    def tearDown(self):
        for value in (self.store_secret, self.key_secret):
            for index in range(len(value)):
                value[index] = 0
        self.temporary.cleanup()

    def _write(self, relative, value, mode=0o600):
        path = self.repo / relative
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(value, encoding="utf-8")
        path.chmod(mode)

    def _executable(self, path, value):
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(value, encoding="utf-8")
        path.chmod(0o700)

    def _write_source(self):
        self._write("authority.txt", "fixed authority\n")
        self._write("product.txt", "product A\n")
        self._write("harmony/build-profile.json5", json.dumps({
            "app": {"signingConfigs": [], "products": [{"name": "default"}]}
        }))
        self._write("harmony/entry/build-profile.json5", json.dumps({
            "buildOption": {"externalNativeOptions": {"arguments": "-DOHOS_STL=c++_static"}}
        }))
        root_lock = {"packages": {"@ohos/example@1.0.0": {
            "name": "@ohos/example", "version": "1.0.0", "registryType": "ohpm",
            "integrity": "sha512-fixture", "resolved": "https://example.invalid/example.har",
        }}}
        entry_lock = {"packages": {"libsuperconnect.so@src/main/cpp/types/libsuperconnect": {
            "name": "libsuperconnect.so", "version": "1.0.0",
            "resolved": "src/main/cpp/types/libsuperconnect", "registryType": "local",
        }}}
        self._write("harmony/oh-package-lock.json5", json.dumps(root_lock))
        self._write("harmony/entry/oh-package-lock.json5", json.dumps(entry_lock))
        self._write("harmony/entry/src/main/cpp/types/libsuperconnect/index.d.ts", "export const x: number;")
        self._write("release/TOOLCHAINS.lock.json", "{}")
        core_builder = '''#!/usr/bin/python3
import hashlib, json, subprocess
from pathlib import Path
root = Path.cwd()
sha = subprocess.check_output(["git", "rev-parse", "HEAD"], text=True).strip()
tree = subprocess.check_output(["git", "rev-parse", "HEAD^{tree}"], text=True).strip()
target = root / ".build/core-ffi/aarch64-unknown-linux-ohos/ffi-release"
target.mkdir(parents=True, exist_ok=True)
archive, manifest = target / "libsuperconnect_core.a", target / "core-abi-manifest-v1.json"
archive.write_bytes((root / "product.txt").read_bytes())
manifest.write_bytes(b"core manifest")
receipt = {"contract":{"name":"superconnect.core-ffi-receipt","version":1},
 "source":{"gitSha":sha,"gitTree":tree,"dirty":False},
 "build":{"target":"aarch64-unknown-linux-ohos","profile":"ffi-release","variant":"full","rustVersion":"1.97.1"},
 "artifact":{"file":archive.name,"sha256":hashlib.sha256(archive.read_bytes()).hexdigest(),"size":archive.stat().st_size},
 "inputs":{"abiManifestSha256":hashlib.sha256(manifest.read_bytes()).hexdigest()}}
(target / "core-ffi-receipt-v1.json").write_text(json.dumps(receipt,sort_keys=True,separators=(",",":"))+"\\n")
print("core fixture complete")
'''
        self._write("tools/build-core-ffi.sh", core_builder, 0o700)
        self._write(".gitignore", ".build/\nharmony/oh_modules/\nharmony/entry/build/\n")

    def _git_commit(self):
        subprocess.run(["git", "init", "-q", str(self.repo)], check=True)
        subprocess.run(["git", "-C", str(self.repo), "config", "user.email", "fixture@invalid"], check=True)
        subprocess.run(["git", "-C", str(self.repo), "config", "user.name", "Fixture"], check=True)
        subprocess.run(["git", "-C", str(self.repo), "add", "."], check=True)
        subprocess.run(["git", "-C", str(self.repo), "commit", "-qm", "fixture"], check=True)
        self.sha = subprocess.check_output(["git", "-C", str(self.repo), "rev-parse", "HEAD"], text=True).strip()

    def _write_caches(self):
        cache = self.root / "dependency-cache"
        package = cache / ".ohpm/example"
        package.mkdir(parents=True)
        (package / "index.js").write_text("fixture", encoding="utf-8")
        (cache / "@ohos").mkdir()
        (cache / "@ohos/example").symlink_to("../.ohpm/example")
        lock = {"packages": {
            "@ohos/example@1.0.0": {"integrity": "sha512-fixture"},
            "libsuperconnect.so@file:entry/src/main/cpp/types/libsuperconnect": {
                "storePath": "entry/src/main/cpp/types/libsuperconnect"
            },
        }}
        (cache / ".ohpm/lock.json5").write_text(json.dumps(lock), encoding="utf-8")
        hvigor = self.root / "hvigor-cache"
        wrapper = hvigor / "wrapper/tool"
        wrapper.mkdir(parents=True)
        (wrapper / "runner.js").write_text("fixture", encoding="utf-8")
        return cache, hvigor

    def _write_deveco(self):
        deveco = self.root / "deveco"
        hvigor = deveco / "tools/hvigor/bin/hvigorw"
        script = f'''#!/usr/bin/python3
import json
from pathlib import Path
profile = json.loads((Path.cwd() / "build-profile.json5").read_text())
material = profile["app"]["signingConfigs"][0]["material"]
import os, sys
assert material["storePassword"] not in json.dumps(dict(os.environ))
assert material["keyPassword"] not in json.dumps(dict(os.environ))
assert material["storePassword"] not in json.dumps(sys.argv)
assert material["keyPassword"] not in json.dumps(sys.argv)
print(material["storePassword"])
print(material["keyPassword"])
if Path({str(self.mode)!r}).read_text().strip() == "mutate-dependency":
    Path({str(self.root / "dependency-cache/.ohpm/example/index.js")!r}).write_text("changed")
output = Path.cwd() / "build/outputs/default/fixture.app"
output.parent.mkdir(parents=True)
if Path({str(self.mode)!r}).read_text().strip() == "embed-secret":
    output.write_text(material["storePassword"])
else:
    output.write_bytes(b"signed app fixture")
'''
        self._executable(hvigor, script)
        for relative in (
            "tools/node/bin/node", "jbr/Contents/Home/bin/java",
            "sdk/default/openharmony/native/llvm/bin/llvm-nm",
        ):
            self._executable(deveco / relative, "#!/bin/sh\nexit 0\n")
        for relative in (
            "sdk/default/hms/toolchains/lib/Provisionsigntool.jar",
            "sdk/default/openharmony/toolchains/lib/hap-sign-tool.jar",
        ):
            path = deveco / relative
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(b"tool")
        return deveco

    def request(self):
        return BuildRequest(
            source_sha=self.sha, output_dir=self.output,
            certificate=self.certificate, provision=self.provision, store=self.store,
            alias="superconnect-release", expected_leaf_sha256=self.leaf,
            deveco=self.deveco, dependency_cache=self.cache, hvigor_cache=self.hvigor_cache,
        )

    def dependencies(self, hook=None, *, now=NOW, clock=None, artifact_verifier=None):
        return BuildDependencies(
            profile_verifier=StaticProfileVerifier(self.evidence),
            pkcs12_verifier=StaticPkcs12Verifier(self.leaf),
            artifact_verifier=artifact_verifier or self.artifact_verifier,
            after_snapshot=hook, now=now, clock=clock,
        )

    def build(self, hook=None, *, dependencies=None):
        environment = {"PATH": str(self.fake_bin) + ":/usr/bin:/bin:/usr/sbin:/sbin"}
        with (
            mock.patch(
                "harmony_release_build.orchestrator.AUTHORITY_FILES", ("authority.txt",)
            ),
            mock.patch(
                "harmony_release_build.orchestrator._tool_evidence",
                return_value={"scope": "FIXTURE_LOCAL_BOUND"},
            ),
        ):
            return build_harmony_release(
                self.repo, self.request(), SecretPair(self.store_secret, self.key_secret),
                environment=environment,
                dependencies=dependencies or self.dependencies(hook),
            )

    def replace_store_snapshot_with_hardlink(self, snapshot, _manifest):
        staged = snapshot.parent / "materials/release.p12"
        staged.unlink()
        os.link(self.store, staged)

    def extrude_store_snapshot_hardlink(self, snapshot, _manifest):
        staged = snapshot.parent / "materials/release.p12"
        os.link(staged, self.root / "extruded-release.p12")
        staged.chmod(0o400)
        status = staged.stat()
        os.utime(staged, ns=(status.st_atime_ns, status.st_mtime_ns + 1))

    def test_clean_archive_build_publishes_local_bound_receipt_with_no_secret_or_overlay_oracle(self):
        receipt = self.build()
        self.assertEqual(["LOCAL_BOUND", "NOT_CLEAN_ROOM", "NOT_STORE_EVIDENCE"], receipt["classification"])
        self.assertEqual(self.sha, receipt["source"]["gitSha"])
        self.assertEqual("LOCAL_LOCK_BOUND_NO_SYMLINK_STAGE", receipt["dependencies"]["status"])
        self.assertNotIn("overlay", json.dumps(receipt).lower())
        self.assertEqual(
            hashlib.sha256(self.certificate.read_bytes()).hexdigest(),
            receipt["materials"]["certificateRawSha256"],
        )
        self.assertNotIn("p12", json.dumps(receipt["materials"]).lower())
        self.assertEqual(receipt["materials"]["provisionSha256"], receipt["artifact"]["embeddedProfileSha256"])
        self.assertEqual(
            {"preflightEpoch": NOW, "completionEpoch": NOW,
             "status": "VALID_AT_BUILD_COMPLETION"},
            receipt["profileValidation"],
        )
        for path in self.output.rglob("*"):
            if path.is_file():
                raw = path.read_bytes()
                self.assertNotIn(b"store-secret-never-log", raw)
                self.assertNotIn(b"key-secret-never-log", raw)
        log = (self.output / "build.sanitized.log").read_text()
        self.assertNotIn("store-secret-never-log", log)
        self.assertNotIn("key-secret-never-log", log)

    def test_core_build_stays_on_requested_commit_during_a_to_b_to_a_live_head_race(self):
        (self.repo / "product.txt").write_text("product B\n", encoding="utf-8")
        subprocess.run(["git", "-C", str(self.repo), "add", "product.txt"], check=True)
        subprocess.run(["git", "-C", str(self.repo), "commit", "-qm", "product B"], check=True)
        sha_b = subprocess.check_output(
            ["git", "-C", str(self.repo), "rev-parse", "HEAD"], text=True
        ).strip()
        subprocess.run(
            ["git", "-C", str(self.repo), "checkout", "--quiet", "--detach", self.sha], check=True
        )
        real_run = release_orchestrator._run

        def race_live_head(command, **kwargs):
            if kwargs.get("phase") != "core-build":
                return real_run(command, **kwargs)
            subprocess.run(
                ["git", "-C", str(self.repo), "checkout", "--quiet", "--detach", sha_b], check=True
            )
            try:
                return real_run(command, **kwargs)
            finally:
                subprocess.run(
                    ["git", "-C", str(self.repo), "checkout", "--quiet", "--detach", self.sha],
                    check=True,
                )

        with mock.patch("harmony_release_build.orchestrator._run", side_effect=race_live_head):
            receipt = self.build()
        self.assertEqual(self.sha, receipt["source"]["gitSha"])
        self.assertEqual(self.sha, receipt["core"]["sourceGitSha"])
        self.assertEqual(
            hashlib.sha256(b"product A\n").hexdigest(), receipt["core"]["archiveSha256"]
        )

    def test_live_source_material_and_dependency_mutations_fail_before_publish(self):
        cases = {
            "source": lambda _snapshot, _manifest: (self.repo / "authority.txt").write_text("changed"),
            "material": lambda _snapshot, _manifest: os.replace(
                self.materials / "replacement.p12", self.store
            ),
            "snapshot": lambda snapshot, _manifest: (
                snapshot.parent / "materials/release.p7b"
            ).write_bytes(b"mutated profile snapshot"),
            "snapshot-hardlink": self.replace_store_snapshot_with_hardlink,
            "snapshot-extrusion": self.extrude_store_snapshot_hardlink,
        }
        (self.materials / "replacement.p12").write_bytes(b"store fixture")
        (self.materials / "replacement.p12").chmod(0o600)
        for name, hook in cases.items():
            with self.subTest(name=name):
                with self.assertRaises(ReleaseBuildError):
                    self.build(hook)
                self.assertFalse(self.output.exists())
                if name == "source":
                    subprocess.run(["git", "-C", str(self.repo), "checkout", "--", "authority.txt"], check=True)
                elif name == "material":
                    self.store.write_bytes(b"store fixture")
                    self.store.chmod(0o600)
                    (self.materials / "replacement.p12").write_bytes(b"store fixture")
                    (self.materials / "replacement.p12").chmod(0o600)
                elif name == "snapshot-hardlink":
                    self.assertEqual(b"store fixture", self.store.read_bytes())
                    self.assertEqual(1, self.store.stat().st_nlink)
                elif name == "snapshot-extrusion":
                    extrusion = self.root / "extruded-release.p12"
                    self.assertEqual({0}, set(extrusion.read_bytes()))
                    self.assertEqual(b"store fixture", self.store.read_bytes())
                    extrusion.unlink()
        self.mode.write_text("mutate-dependency", encoding="utf-8")
        with self.assertRaises(ReleaseBuildError):
            self.build()
        self.assertFalse(self.output.exists())
        self.mode.write_text("embed-secret", encoding="utf-8")
        calls = self.artifact_verifier.calls
        with self.assertRaises(ReleaseBuildError):
            self.build()
        self.assertEqual(calls, self.artifact_verifier.calls)
        self.assertFalse(self.output.exists())

    def test_profile_must_still_be_valid_at_build_completion(self):
        epochs = iter((NOW, self.evidence["content"]["validity"]["not-after"]))
        dependencies = self.dependencies(now=None, clock=lambda: next(epochs))
        with self.assertRaises(ReleaseBuildError) as caught:
            self.build(dependencies=dependencies)
        self.assertEqual("release-profile-expired-during-build", caught.exception.code)
        self.assertFalse(self.output.exists())

    def test_platform_postverify_exceptions_are_normalized(self):
        class FailingVerifier:
            def __init__(inner, error):
                inner.error = error

            def verify(inner, *_args, **_kwargs):
                raise inner.error

        errors = (
            HarmonyReleaseArtifactError("fixture", "private path must not escape"),
            SigningProfileError("private path must not escape"),
        )
        for error in errors:
            with self.subTest(error=type(error).__name__):
                dependencies = self.dependencies(artifact_verifier=FailingVerifier(error))
                with self.assertRaises(ReleaseBuildError) as caught:
                    self.build(dependencies=dependencies)
                self.assertEqual("release-artifact-postverify", caught.exception.code)
                self.assertFalse(self.output.exists())

    def test_shell_entrypoint_has_no_password_env_or_persistent_overlay_contract(self):
        source = (ROOT / "harmony/build-app-store.sh").read_text(encoding="utf-8")
        self.assertIn("unset SC_HARMONY_STORE_PASSWORD SC_HARMONY_KEY_PASSWORD", source)
        self.assertNotIn("set store password only", source)
        self.assertNotIn("BUILD_PROFILE", source)
        self.assertIn("build-harmony-release.py", source)
        self.assertIn("status --porcelain=v1 --untracked-files=all", source)
        self.assertNotIn("dirname", source)
        self.assertEqual(2, source.count("</dev/null"))

    def test_material_parent_close_failure_blocks_before_publication(self):
        calls = 0

        def close_then_fail_once(material):
            nonlocal calls
            real_close_material(material)
            calls += 1
            if calls == 1:
                raise ReleaseBuildBlocked("material-parent-close")

        with mock.patch(
            "harmony_release_build.orchestrator.close_material",
            side_effect=close_then_fail_once,
        ):
            with self.assertRaises(ReleaseBuildBlocked) as caught:
                self.build()
        self.assertEqual("material-parent-close", caught.exception.code)
        self.assertEqual(3, calls)
        self.assertFalse(self.output.exists())


if __name__ == "__main__":
    unittest.main()
