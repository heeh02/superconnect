#!/usr/bin/env python3
"""Fail-closed tests for clean-source and physical-companion release provenance."""

from __future__ import annotations

import hashlib
import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tools"))

from release_source_provenance import (  # noqa: E402
    ReleaseSourceProvenanceError,
    _ReleaseSourceFixture,
    verify_release_source,
)


class ReleaseSourceProvenanceTests(unittest.TestCase):
    def setUp(self) -> None:
        self.temporary = tempfile.TemporaryDirectory(prefix="sc-release-source-")
        self.root = Path(self.temporary.name)
        self.repository = self.root / "repository"
        self.repository.mkdir()
        self.git("init", "--quiet")
        self.git("config", "user.name", "Superconnect Fixture")
        self.git("config", "user.email", "fixture@superconnect.invalid")
        (self.repository / "source.txt").write_text("source\n", encoding="utf-8")
        self.git("add", "source.txt")
        self.git("commit", "--quiet", "-m", "fixture source")
        self.head = self.git("rev-parse", "HEAD").stdout.strip()

        self.release_set = self.root / "release-set"
        self.release_set.mkdir()
        self.artifacts = []
        for edition in ("free", "vip"):
            payload = ("physical-android-%s\n" % edition).encode()
            digest = hashlib.sha256(payload).hexdigest()
            relative = "artifacts/android/superconnect-%s-%s.apk" % (edition, digest)
            destination = self.release_set / relative
            destination.parent.mkdir(parents=True, exist_ok=True)
            destination.write_bytes(payload)
            self.artifacts.append({
                "name": "android-%s" % edition,
                "file": relative,
                "platform": "android",
                "roles": ["receiver"],
                "edition": edition,
                "bundleId": "com.superconnect.receiver" + (".vip" if edition == "vip" else ""),
                "version": "0.2.1",
                "build": "3",
                "capabilities": ["tcp-receiver"],
                "privateMarkers": ["sc_android_standard_composition_v1"] if edition == "vip" else [],
            })
        self.base = {
            "release": {
                "id": "source-provenance-test",
                "gitSha": self.head,
                "dirty": False,
                "createdAtUtc": "2026-08-12T00:00:00Z",
                "version": "0.2.1",
                "build": "3",
            },
            "compatibility": {
                "companionCompatibilityId": "sc-core1-frame1-auth1-cap1",
                "coreAbi": 1,
                "protocol": {"frame": 1, "auth": "SC-AUTH-v1", "capability": 1},
            },
            "artifacts": self.artifacts,
        }
        self.base_path = self.release_set / "base-draft.json"
        self.write_base()

    def tearDown(self) -> None:
        self.temporary.cleanup()

    def git(self, *arguments: str) -> subprocess.CompletedProcess[str]:
        result = subprocess.run(
            ["git", "-C", str(self.repository), *arguments],
            check=False,
            capture_output=True,
            text=True,
        )
        self.assertEqual(0, result.returncode, result.stderr)
        return result

    def write_base(self) -> None:
        self.base_path.write_text(
            json.dumps(self.base, indent=2, sort_keys=True) + "\n", encoding="utf-8"
        )

    def assert_code(self, expected: str) -> None:
        with self.assertRaises(ReleaseSourceProvenanceError) as caught:
            verify_release_source(self.base_path, "windows", self.repository)
        self.assertEqual(expected, caught.exception.code)

    def test_clean_head_and_content_addressed_companion_pair_are_accepted(self) -> None:
        self.assertEqual(
            self.head,
            verify_release_source(self.base_path, "windows", self.repository),
        )

    def test_stale_sha_and_dirty_declaration_fail_closed(self) -> None:
        self.base["release"]["gitSha"] = "f" * 40
        self.write_base()
        self.assert_code("source-commit")

        self.base["release"]["gitSha"] = self.head
        self.base["release"]["dirty"] = True
        self.write_base()
        self.assert_code("source-dirty")

    def test_tracked_or_untracked_worktree_changes_fail_closed(self) -> None:
        (self.repository / "source.txt").write_text("changed\n", encoding="utf-8")
        self.assert_code("source-dirty")
        self.git("checkout", "--", "source.txt")

        (self.repository / "untracked.txt").write_text("untracked\n", encoding="utf-8")
        self.assert_code("source-dirty")

    def test_fixture_companion_is_rejected_in_real_mode_but_fixture_hook_is_explicit(self) -> None:
        fixture = self.release_set / "artifacts" / "android-free.bin"
        fixture.write_bytes(b"fixture\n")
        self.base["artifacts"][0]["file"] = "artifacts/android-free.bin"
        self.write_base()
        self.assert_code("companion-artifact")

        self.assertEqual(
            self.head,
            verify_release_source(
                self.base_path,
                "windows",
                self.repository,
                _fixture=_ReleaseSourceFixture(self.head),
            ),
        )


if __name__ == "__main__":
    unittest.main()
