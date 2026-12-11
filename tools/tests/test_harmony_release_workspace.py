#!/usr/bin/env python3
"""Clean archive, no-symlink dependency, material snapshot, and secret cleanup tests."""

from __future__ import annotations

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

from harmony_release_build.contracts import ReleaseBuildBlocked, ReleaseBuildError  # noqa: E402
from harmony_release_build.workspace import (  # noqa: E402
    archive_clean_commit, checkout_clean_commit, close_material, remove_secret_copies, require_clean_source,
    sanitize_raw_log, snapshot_material, stage_dependencies, verify_dependencies,
    verify_material_snapshot, verify_original_material,
    verify_source_snapshot, wipe_material_snapshot, wipe_secret_file,
)


class HarmonyReleaseWorkspaceTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory(prefix="sc-harmony-release-workspace-")
        self.root = Path(self.temporary.name).resolve()
        self.repo = self.root / "repo"
        self.repo.mkdir()
        self._write_source()
        subprocess.run(["git", "init", "-q", str(self.repo)], check=True)
        subprocess.run(["git", "-C", str(self.repo), "config", "user.email", "fixture@invalid"], check=True)
        subprocess.run(["git", "-C", str(self.repo), "config", "user.name", "Fixture"], check=True)
        subprocess.run(["git", "-C", str(self.repo), "add", "."], check=True)
        subprocess.run(["git", "-C", str(self.repo), "commit", "-qm", "fixture"], check=True)
        self.sha = subprocess.check_output(
            ["git", "-C", str(self.repo), "rev-parse", "HEAD"], text=True
        ).strip()

    def tearDown(self):
        self.temporary.cleanup()

    def _write(self, relative, value, mode=0o600):
        path = self.repo / relative
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(value, encoding="utf-8")
        path.chmod(mode)

    def _write_source(self):
        root_package = {
            "packages": {"@ohos/example@1.0.0": {
                "name": "@ohos/example", "version": "1.0.0", "registryType": "ohpm",
                "integrity": "sha512-fixture", "resolved": "https://example.invalid/package.har",
            }}
        }
        entry_package = {"packages": {
            "libsuperconnect.so@src/main/cpp/types/libsuperconnect": {
                "name": "libsuperconnect.so", "version": "1.0.0",
                "resolved": "src/main/cpp/types/libsuperconnect", "registryType": "local",
            }
        }}
        self._write("harmony/build-profile.json5", '{"app":{"signingConfigs":[],"products":[{"name":"default"}]}}')
        self._write("harmony/entry/build-profile.json5", '{"buildOption":{"externalNativeOptions":{"arguments":"-DOHOS_STL=c++_static"}}}')
        self._write("harmony/oh-package-lock.json5", json.dumps(root_package))
        self._write("harmony/entry/oh-package-lock.json5", json.dumps(entry_package))
        self._write("harmony/entry/src/main/cpp/types/libsuperconnect/index.d.ts", "export const x: number;")
        self._write("release/TOOLCHAINS.lock.json", "{}")
        self._write("tracked.txt", "fixed source\n")
        self._write(".gitignore", "harmony/oh_modules/\nharmony/entry/build/\nharmony/entry/.cxx/\n")

    def _dependency_cache(self):
        cache = self.root / "dependency-cache"
        cache.mkdir(mode=0o700)
        registry = cache / ".ohpm/example"
        registry.mkdir(parents=True)
        (registry / "index.js").write_text("fixture", encoding="utf-8")
        link = cache / "@ohos/example"
        link.parent.mkdir(parents=True)
        link.symlink_to("../.ohpm/example")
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
        (wrapper / "runner-link").symlink_to("runner.js")
        return cache, hvigor

    def test_git_archive_excludes_ignored_live_outputs_and_detects_source_mutation(self):
        (self.repo / "harmony/entry/build").mkdir(parents=True)
        (self.repo / "harmony/entry/build/live.bin").write_bytes(b"live")
        source = require_clean_source(self.repo, self.sha)
        self.assertEqual(self.sha, source["gitSha"])
        destination = self.root / "snapshot"
        manifest = archive_clean_commit(self.repo, source["gitSha"], source["gitTree"], destination)
        self.assertFalse((destination / "harmony/entry/build").exists())
        self.assertEqual("fixed source\n", (destination / "tracked.txt").read_text())
        verify_source_snapshot(destination, manifest)
        (self.repo / "tracked.txt").write_text("mutated\n", encoding="utf-8")
        with self.assertRaises(ReleaseBuildError):
            require_clean_source(self.repo, self.sha)

    def test_dependency_staging_dereferences_symlinks_binds_all_locks_and_detects_mutation(self):
        destination = self.root / "snapshot"
        source = require_clean_source(self.repo, self.sha)
        archive_clean_commit(self.repo, source["gitSha"], source["gitTree"], destination)
        cache, hvigor = self._dependency_cache()
        temporary = self.root / "temp"
        temporary.mkdir(mode=0o700)
        evidence = stage_dependencies(cache, hvigor, destination, temporary)
        self.assertFalse(any(path.is_symlink() for path in (destination / "harmony/oh_modules").rglob("*")))
        self.assertFalse(any(path.is_symlink() for path in (temporary / "hvigor-user-home").rglob("*")))
        verify_dependencies(cache, hvigor, destination, evidence)
        (cache / ".ohpm/example/index.js").write_text("changed", encoding="utf-8")
        with self.assertRaises(ReleaseBuildError):
            verify_dependencies(cache, hvigor, destination, evidence)

    def test_explicit_commit_archive_and_checkout_ignore_a_to_b_to_a_head_race(self):
        source_a = require_clean_source(self.repo, self.sha)
        (self.repo / "tracked.txt").write_text("commit B\n", encoding="utf-8")
        subprocess.run(["git", "-C", str(self.repo), "add", "tracked.txt"], check=True)
        subprocess.run(["git", "-C", str(self.repo), "commit", "-qm", "commit B"], check=True)
        sha_b = subprocess.check_output(
            ["git", "-C", str(self.repo), "rev-parse", "HEAD"], text=True
        ).strip()
        self.assertNotEqual(self.sha, sha_b)
        destination = self.root / "snapshot-a"
        manifest = archive_clean_commit(
            self.repo, source_a["gitSha"], source_a["gitTree"], destination
        )
        subprocess.run(
            ["git", "-C", str(self.repo), "checkout", "--quiet", "--detach", self.sha], check=True
        )
        self.assertEqual("fixed source\n", (destination / "tracked.txt").read_text())
        self.assertEqual(source_a["gitSha"], manifest["gitSha"])
        self.assertEqual(source_a["gitTree"], manifest["gitTree"])
        checkout = self.root / "checkout-a"
        identity = checkout_clean_commit(self.repo, self.sha, source_a["gitTree"], checkout)
        self.assertEqual(source_a, identity)
        self.assertEqual("fixed source\n", (checkout / "tracked.txt").read_text())

    def test_material_snapshot_uses_retained_parent_identity_and_detects_replacement(self):
        private = self.root / "private"
        snapshots = self.root / "snapshots"
        private.mkdir(mode=0o700)
        snapshots.mkdir(mode=0o700)
        original = private / "release.p12"
        original.write_bytes(b"private-key-store")
        original.chmod(0o600)
        value = snapshot_material(original, snapshots / "release.p12", ".p12", True)
        replacement = private / "replacement.p12"
        replacement.write_bytes(b"private-key-store")
        replacement.chmod(0o600)
        os.replace(replacement, original)
        with self.assertRaises(ReleaseBuildError):
            verify_original_material(value)
        wipe_material_snapshot(value)
        close_material(value)
        self.assertFalse(value.snapshot.exists())

    def test_material_snapshot_raw_hash_is_reverified_after_build(self):
        private = self.root / "private-snapshot"
        snapshots = self.root / "snapshots-raw"
        private.mkdir(mode=0o700)
        snapshots.mkdir(mode=0o700)
        original = private / "release.cer"
        original.write_bytes(b"certificate-A")
        value = snapshot_material(original, snapshots / "release.cer", ".cer", False)
        value.snapshot.write_bytes(b"certificate-B")
        with self.assertRaises(ReleaseBuildError) as caught:
            verify_material_snapshot(value)
        self.assertEqual("material-snapshot-changed", caught.exception.code)
        close_material(value)

    def test_hardlink_replacement_is_never_verified_or_wiped_through_snapshot_path(self):
        private = self.root / "private-hardlink"
        snapshots = self.root / "snapshots-hardlink"
        private.mkdir(mode=0o700)
        snapshots.mkdir(mode=0o700)
        original = private / "release.p12"
        original.write_bytes(b"original-private-key-store")
        original.chmod(0o600)
        value = snapshot_material(original, snapshots / "release.p12", ".p12", True)
        verify_material_snapshot(value)
        value.snapshot.unlink()
        os.link(original, value.snapshot)
        self.assertEqual(2, original.stat().st_nlink)
        with self.assertRaises(ReleaseBuildError) as changed:
            verify_material_snapshot(value)
        self.assertEqual("material-snapshot-changed", changed.exception.code)
        with self.assertRaises(ReleaseBuildBlocked) as blocked_cleanup:
            wipe_material_snapshot(value)
        self.assertEqual("material-snapshot-name-binding", blocked_cleanup.exception.code)
        self.assertEqual(b"original-private-key-store", original.read_bytes())
        value.snapshot.unlink()
        close_material(value)
        self.assertEqual(1, original.stat().st_nlink)

    def test_retained_snapshot_fd_zeroizes_an_extruded_exact_inode_without_touching_source(self):
        private = self.root / "private-extrusion"
        snapshots = self.root / "snapshots-extrusion"
        private.mkdir(mode=0o700)
        snapshots.mkdir(mode=0o700)
        original = private / "release.p12"
        original.write_bytes(b"original-key-store")
        original.chmod(0o600)
        value = snapshot_material(original, snapshots / "release.p12", ".p12", True)
        extrusion = self.root / "extruded-release.p12"
        os.link(value.snapshot, extrusion)
        value.snapshot.chmod(0o400)
        status = value.snapshot.stat()
        os.utime(value.snapshot, ns=(status.st_atime_ns, status.st_mtime_ns + 1))
        self.assertEqual(2, extrusion.stat().st_nlink)
        with self.assertRaises(ReleaseBuildError):
            verify_material_snapshot(value)
        with self.assertRaises(ReleaseBuildBlocked) as cleanup:
            wipe_material_snapshot(value)
        self.assertEqual("material-snapshot-link-count", cleanup.exception.code)
        self.assertFalse(value.snapshot.exists())
        self.assertEqual({0}, set(extrusion.read_bytes()))
        self.assertEqual(b"original-key-store", original.read_bytes())
        close_material(value)
        extrusion.unlink()

    def test_ancestor_symlink_and_partial_snapshot_write_fail_closed_without_fd_leak(self):
        private = self.root / "private"
        private.mkdir(mode=0o700)
        original = private / "release.p12"
        original.write_bytes(b"secret-store")
        original.chmod(0o600)
        link = self.root / "linked"
        link.symlink_to(private, target_is_directory=True)
        snapshots = self.root / "snapshots"
        snapshots.mkdir(mode=0o700)
        with self.assertRaises(ReleaseBuildError):
            snapshot_material(link / "release.p12", snapshots / "one.p12", ".p12", True)
        descriptors_before = len(list(Path("/dev/fd").iterdir()))
        with mock.patch("harmony_release_build.materials.os.write", side_effect=OSError("injected")):
            with self.assertRaises(ReleaseBuildError):
                snapshot_material(original, snapshots / "two.p12", ".p12", True)
        self.assertFalse((snapshots / "two.p12").exists())
        self.assertEqual(descriptors_before, len(list(Path("/dev/fd").iterdir())))

    def test_stream_secret_scan_handles_chunk_boundary_and_wipes_detected_copy(self):
        secret = bytearray(b"boundary-secret")
        for index in range(12):
            (self.root / ("clean-%02d" % index)).write_bytes(("clean-%02d" % index).encode())
        descriptors = len(list(Path("/dev/fd").iterdir()))
        remove_secret_copies(self.root, (secret,), (), fail_on_found=False)
        self.assertEqual(descriptors, len(list(Path("/dev/fd").iterdir())))
        copy = self.root / "private-copy"
        copy.write_bytes(b"x" * (1024 * 1024 - 4) + bytes(secret) + b"tail")
        with self.assertRaises(ReleaseBuildError):
            remove_secret_copies(self.root, (secret,), ())
        self.assertFalse(copy.exists())
        for index in range(len(secret)):
            secret[index] = 0

    def test_raw_log_and_copy_scan_redact_json_escaped_quote_and_backslash_password(self):
        secret = bytearray(b'quoted"and\\escaped')
        escaped = b'quoted\\"and\\\\escaped'
        raw_log = self.root / "escaped.stdout.raw"
        raw_log.write_bytes(b"prefix=" + escaped + b"\n")
        sanitized = sanitize_raw_log(raw_log, (secret,), ())
        self.assertNotIn("quoted", sanitized)
        self.assertIn("*", sanitized)
        self.assertFalse(raw_log.exists())
        escaped_copy = self.root / "escaped-copy"
        escaped_copy.write_bytes(escaped)
        with self.assertRaises(ReleaseBuildError) as caught:
            remove_secret_copies(self.root, (secret,), ())
        self.assertEqual("secret-copy-detected", caught.exception.code)
        self.assertFalse(escaped_copy.exists())
        for index in range(len(secret)):
            secret[index] = 0


if __name__ == "__main__":
    unittest.main()
