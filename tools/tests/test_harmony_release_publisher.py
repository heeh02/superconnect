#!/usr/bin/env python3
"""Directory-fd no-replace and durability quarantine tests."""

from __future__ import annotations

import os
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tools"))

from harmony_release_build.contracts import ReleaseBuildBlocked, ReleaseBuildError  # noqa: E402
from harmony_release_build.publisher import publish_release_dossier  # noqa: E402


class HarmonyReleasePublisherTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory(prefix="sc-harmony-publisher-")
        self.root = Path(self.temporary.name).resolve()
        self.parent = self.root / "private"
        self.parent.mkdir(mode=0o700)
        self.output = self.parent / "release-dossier"

    def tearDown(self):
        self.temporary.cleanup()

    def publish(self):
        publish_release_dossier(
            self.output, "standard.app", b"artifact", b"sanitized log",
            {"contract": {"name": "fixture", "version": 1}},
        )

    def test_success_is_one_atomic_directory_and_never_replaces(self):
        self.publish()
        self.assertEqual(
            ["build.sanitized.log", "release-build-receipt-v1.json", "standard.app"],
            sorted(path.name for path in self.output.iterdir()),
        )
        with self.assertRaises(ReleaseBuildError):
            self.publish()

    def test_pre_rename_failure_removes_private_stage(self):
        with mock.patch(
            "harmony_release_build.publisher.rename_no_replace",
            side_effect=ReleaseBuildError("injected"),
        ):
            with self.assertRaises(ReleaseBuildError):
                self.publish()
        self.assertFalse(self.output.exists())
        self.assertEqual([], list(self.parent.iterdir()))

    def test_post_rename_parent_fsync_failure_quarantines_and_never_returns_ready(self):
        real_fsync, calls = os.fsync, 0

        def fsync(descriptor):
            nonlocal calls
            calls += 1
            if calls == 5:
                raise OSError("injected parent fsync")
            return real_fsync(descriptor)

        with mock.patch("harmony_release_build.publisher.os.fsync", side_effect=fsync):
            with self.assertRaises(ReleaseBuildBlocked) as caught:
                self.publish()
        self.assertEqual("publish-rollback-incomplete-quarantined", caught.exception.code)
        self.assertFalse(self.output.exists())
        quarantines = list(self.parent.glob(".superconnect-harmony-release.quarantine.*"))
        self.assertEqual(1, len(quarantines))

    def test_stage_cleanup_failure_is_explicit_blocked(self):
        with (
            mock.patch(
                "harmony_release_build.publisher.rename_no_replace",
                side_effect=ReleaseBuildError("injected"),
            ),
            mock.patch("harmony_release_build.publisher.os.unlink", side_effect=OSError("injected")),
        ):
            with self.assertRaises(ReleaseBuildBlocked) as caught:
                self.publish()
        self.assertEqual("publish-rollback-incomplete", caught.exception.code)

    def test_artifact_name_and_stage_open_failure_leave_no_stage(self):
        with self.assertRaises(ReleaseBuildError):
            publish_release_dossier(
                self.output, "../escape.app", b"artifact", b"log", {"contract": {}}
            )
        real_open = os.open

        def open_file(path, *args, **kwargs):
            if isinstance(path, str) and path.startswith(".superconnect-harmony-release."):
                raise OSError("injected stage open")
            return real_open(path, *args, **kwargs)

        with mock.patch("harmony_release_build.publisher.os.open", side_effect=open_file):
            with self.assertRaises(ReleaseBuildError):
                self.publish()
        self.assertEqual([], list(self.parent.iterdir()))


if __name__ == "__main__":
    unittest.main()
