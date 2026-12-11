#!/usr/bin/env python3
"""Native-format and advancement tests for Direct update-feed v1."""

from __future__ import annotations

import hashlib
import json
import os
import sys
import tempfile
import unittest
import xml.etree.ElementTree as ET
from contextlib import contextmanager
from pathlib import Path
from unittest import mock


ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT))
sys.path.insert(0, str(ROOT / "tools"))

import direct_update_feed_v1 as feed_module  # noqa: E402
from direct_update_feed_v1 import SC_NS, SPARKLE_NS, generate_feed  # noqa: E402
from release_manifest import ReleaseManifestError  # noqa: E402
from tools.tests.direct_release_v4_fixture import DirectReleaseFixture  # noqa: E402


class DirectUpdateFeedV1Tests(unittest.TestCase):
    def setUp(self) -> None:
        self.temporary = tempfile.TemporaryDirectory(prefix="sc-direct-feed-v1-")
        self.root = Path(self.temporary.name)
        self.fixture = DirectReleaseFixture(self.root)

    def tearDown(self) -> None:
        self.temporary.cleanup()

    @staticmethod
    def predecessor(manifest: Path, feed: bytes) -> dict[str, str]:
        value = json.loads(manifest.read_text(encoding="utf-8"))
        return {
            "releaseId": value["release"]["id"],
            "version": value["release"]["version"],
            "build": value["release"]["build"],
            "snapshotSha256": hashlib.sha256(feed).hexdigest(),
        }

    def test_sparkle_and_winsparkle_use_rss_without_fake_fixture_signatures(self) -> None:
        for platform in ("macos", "windows"):
            with self.subTest(platform=platform):
                manifest = self.fixture.bind(platform, "1")
                output = self.root / platform / "appcast.xml"
                generate_feed(manifest, output, fixture=True)
                rss = ET.fromstring(output.read_bytes())
                self.assertEqual("rss", rss.tag)
                item = rss.find("channel/item")
                self.assertIsNotNone(item)
                assert item is not None
                enclosure = item.find("enclosure")
                self.assertIsNotNone(enclosure)
                assert enclosure is not None
                self.assertNotIn("{%s}edSignature" % SPARKLE_NS, enclosure.attrib)
                self.assertEqual(
                    "1", item.findtext("{%s}version" % SPARKLE_NS)
                )
                self.assertEqual(
                    "fixture",
                    rss.findtext("channel/{%s}evidenceClass" % SC_NS),
                )

    def test_feed_identity_includes_exact_platform_architectures(self) -> None:
        windows = self.fixture.bind("windows", "1")
        windows_output = self.root / "windows-architecture/appcast.xml"
        generate_feed(windows, windows_output, fixture=True)
        self.assertEqual(
            "x64",
            ET.fromstring(windows_output.read_bytes()).findtext(
                "channel/item/{%s}architectures" % SC_NS
            ),
        )
        android = self.fixture.bind("android", "1")
        android_output = self.root / "android-architecture/update.json"
        generate_feed(android, android_output, fixture=True)
        self.assertEqual(
            ["arm64-v8a"],
            json.loads(android_output.read_text(encoding="utf-8"))["architectures"],
        )

    def test_android_uses_package_metadata_without_a_fake_feed_signature(self) -> None:
        manifest = self.fixture.bind("android", "1")
        output = self.root / "android-feed/update.json"
        generate_feed(manifest, output, fixture=True)
        value = json.loads(output.read_text(encoding="utf-8"))
        self.assertEqual(
            ("android", "android-apk", "com.superconnect.receiver"),
            (
                value["platform"],
                value["package"]["format"],
                value["package"]["installedIdentity"]["id"],
            ),
        )
        self.assertNotIn("signature", value)
        self.assertEqual("4" * 64, value["package"]["signerSha256"])

    def test_beta_rss_uses_the_native_sparkle_channel(self) -> None:
        manifest = self.fixture.bind("macos", "1", channel="beta")
        output = self.root / "beta/appcast.xml"
        generate_feed(manifest, output, fixture=True)
        item = ET.fromstring(output.read_bytes()).find("channel/item")
        self.assertIsNotNone(item)
        assert item is not None
        self.assertEqual("beta", item.findtext("{%s}channel" % SPARKLE_NS))

    def test_feed_advances_atomically_and_retains_exact_previous_snapshot(self) -> None:
        first_manifest = self.fixture.bind("macos", "1")
        output = self.root / "public/macos/stable/appcast.xml"
        generate_feed(first_manifest, output, fixture=True)
        before = output.read_bytes()
        predecessor = self.predecessor(first_manifest, before)
        next_manifest = self.fixture.bind("macos", "2", predecessor=predecessor)
        result = generate_feed(next_manifest, output, fixture=True)
        self.assertNotEqual(before, output.read_bytes())
        self.assertIsNotNone(result["snapshot"])
        assert result["snapshot"] is not None
        self.assertEqual(before, result["snapshot"].read_bytes())
        self.assertIn(predecessor["snapshotSha256"], result["snapshot"].name)
        self.assertEqual(
            "macos-stable-2",
            ET.fromstring(output.read_bytes()).findtext(
                "channel/item/{%s}releaseId" % SC_NS
            ),
        )

    def test_snapshot_and_feed_directory_sync_order_precedes_success(self) -> None:
        first = self.fixture.bind("macos", "1")
        output = self.root / "durable/appcast.xml"
        output.parent.mkdir(parents=True)
        generate_feed(first, output, fixture=True)
        before = output.read_bytes()
        successor = self.fixture.bind(
            "macos", "2", predecessor=self.predecessor(first, before)
        )
        events: list[str] = []
        real_link = os.link
        real_replace = os.replace

        def linked(source, destination):
            events.append("link:" + Path(destination).parent.name)
            return real_link(source, destination)

        def replaced(source, destination):
            events.append("replace:" + Path(destination).parent.name)
            return real_replace(source, destination)

        def synced(directory):
            events.append("sync:" + Path(directory).name)

        with mock.patch.object(feed_module.os, "link", side_effect=linked), \
             mock.patch.object(feed_module.os, "replace", side_effect=replaced), \
             mock.patch.object(
                 feed_module, "_fsync_directory", side_effect=synced, create=True
             ):
            generate_feed(successor, output, fixture=True)
        required = ["sync:durable", "link:snapshots", "sync:snapshots", "replace:durable", "sync:durable"]
        cursor = 0
        for event in events:
            if cursor < len(required) and event == required[cursor]:
                cursor += 1
        self.assertEqual(required, required[:cursor], events)

    def test_snapshot_directory_sync_failure_leaves_active_feed_unchanged(self) -> None:
        first = self.fixture.bind("macos", "1")
        output = self.root / "durability-failure/appcast.xml"
        output.parent.mkdir(parents=True)
        generate_feed(first, output, fixture=True)
        before = output.read_bytes()
        successor = self.fixture.bind(
            "macos", "2", predecessor=self.predecessor(first, before)
        )

        real_sync = feed_module._fsync_directory

        def fail_sync(directory):
            if Path(directory).name == "snapshots":
                raise ReleaseManifestError(
                    "feed-durability",
                    "$.feed",
                    "injected snapshot-directory sync failure",
                )
            return real_sync(directory)

        with mock.patch.object(
            feed_module, "_fsync_directory", side_effect=fail_sync, create=True
        ):
            with self.assertRaises(ReleaseManifestError) as raised:
                generate_feed(successor, output, fixture=True)
        self.assertEqual("feed-durability", raised.exception.code)
        self.assertEqual(before, output.read_bytes())

    def test_retry_syncs_existing_snapshot_before_replacing_feed(self) -> None:
        first = self.fixture.bind("macos", "1")
        output = self.root / "snapshot-retry/appcast.xml"
        generate_feed(first, output, fixture=True)
        before = output.read_bytes()
        successor = self.fixture.bind(
            "macos", "2", predecessor=self.predecessor(first, before)
        )
        real_sync = feed_module._fsync_directory

        def fail_first_snapshot_sync(directory):
            if (
                Path(directory).name == "snapshots"
                and not fail_first_snapshot_sync.failed
            ):
                fail_first_snapshot_sync.failed = True
                raise ReleaseManifestError(
                    "feed-durability", "$.feed", "injected first snapshot sync failure"
                )
            return real_sync(directory)

        fail_first_snapshot_sync.failed = False
        with mock.patch.object(
            feed_module,
            "_fsync_directory",
            side_effect=fail_first_snapshot_sync,
        ):
            with self.assertRaises(ReleaseManifestError):
                generate_feed(successor, output, fixture=True)
        snapshot = (
            output.parent
            / "snapshots"
            / ("appcast-%s.xml" % hashlib.sha256(before).hexdigest())
        )
        self.assertEqual(before, output.read_bytes())
        self.assertEqual(before, snapshot.read_bytes())

        events: list[str] = []
        real_replace = os.replace

        def sync(directory):
            events.append("sync:" + Path(directory).name)
            return real_sync(directory)

        def replace(source, destination):
            events.append("replace:" + Path(destination).name)
            return real_replace(source, destination)

        with mock.patch.object(
            feed_module, "_fsync_directory", side_effect=sync
        ), mock.patch.object(feed_module.os, "replace", side_effect=replace):
            generate_feed(successor, output, fixture=True)
        snapshot_sync = events.index("sync:snapshots")
        feed_replace = events.index("replace:appcast.xml")
        self.assertLess(snapshot_sync, feed_replace, events)

    def test_non_posix_publication_fails_before_creating_a_feed(self) -> None:
        manifest = self.fixture.bind("android", "1")
        output = self.root / "unsupported/update.json"
        with mock.patch.object(feed_module.os, "name", "nt"):
            with self.assertRaises(ReleaseManifestError) as raised:
                generate_feed(manifest, output, fixture=True)
        self.assertEqual("feed-durability", raised.exception.code)
        self.assertFalse(output.exists())

    def test_replace_directory_sync_failure_never_reports_success(self) -> None:
        first = self.fixture.bind("macos", "1")
        output = self.root / "replace-sync/appcast.xml"
        generate_feed(first, output, fixture=True)
        before = output.read_bytes()
        successor = self.fixture.bind(
            "macos", "2", predecessor=self.predecessor(first, before)
        )
        replaced = False
        real_replace = os.replace
        real_sync = feed_module._fsync_directory

        def replace(source, destination):
            nonlocal replaced
            result = real_replace(source, destination)
            replaced = True
            return result

        def sync(directory):
            if replaced and Path(directory) == output.parent:
                raise ReleaseManifestError(
                    "feed-durability",
                    "$.feed",
                    "injected post-replace directory sync failure",
                )
            return real_sync(directory)

        with mock.patch.object(feed_module.os, "replace", side_effect=replace), \
             mock.patch.object(feed_module, "_fsync_directory", side_effect=sync):
            with self.assertRaises(ReleaseManifestError) as raised:
                generate_feed(successor, output, fixture=True)
        self.assertEqual("feed-durability", raised.exception.code)
        # A rename may already be visible; the raised error explicitly withholds durability.
        self.assertNotEqual(before, output.read_bytes())

    def test_downgrade_and_equal_native_build_leave_active_feed_unchanged(self) -> None:
        current_manifest = self.fixture.bind("macos", "2")
        output = self.root / "public/appcast.xml"
        generate_feed(current_manifest, output, fixture=True)
        before = output.read_bytes()
        predecessor = self.predecessor(current_manifest, before)
        for build in ("1", "2.0"):
            candidate = self.fixture.bind("macos", build, predecessor=predecessor)
            with self.subTest(build=build):
                with self.assertRaises(ReleaseManifestError) as raised:
                    generate_feed(candidate, output, fixture=True)
                self.assertEqual("feed-not-advancing", raised.exception.code)
                self.assertEqual(before, output.read_bytes())

    def test_predecessor_platform_mismatch_is_rejected_before_publication(self) -> None:
        mac_manifest = self.fixture.bind("macos", "1")
        mac_feed = self.root / "mac/appcast.xml"
        generate_feed(mac_manifest, mac_feed, fixture=True)
        before = mac_feed.read_bytes()
        predecessor = self.predecessor(mac_manifest, before)
        windows_manifest = self.fixture.bind(
            "windows", "2", predecessor=predecessor
        )
        windows_feed = self.root / "windows/appcast.xml"
        with self.assertRaises(ReleaseManifestError) as raised:
            generate_feed(
                windows_manifest,
                windows_feed,
                fixture=True,
                previous_feed=mac_feed,
            )
        self.assertEqual("feed-predecessor", raised.exception.code)
        self.assertFalse(windows_feed.exists())

    def test_windows_predecessor_cannot_cross_architecture(self) -> None:
        first = self.fixture.bind("windows", "1")
        output = self.root / "windows-arch/appcast.xml"
        generate_feed(first, output, fixture=True)
        root = ET.fromstring(output.read_bytes())
        architecture = root.find("channel/item/{%s}architectures" % SC_NS)
        self.assertIsNotNone(architecture)
        assert architecture is not None
        architecture.text = "arm64"
        mutated = (
            b'<?xml version="1.0" encoding="UTF-8"?>\n'
            + ET.tostring(root, encoding="utf-8", short_empty_elements=True)
            + b"\n"
        )
        output.write_bytes(mutated)
        successor = self.fixture.bind(
            "windows",
            "2",
            predecessor=self.predecessor(first, mutated),
        )
        with self.assertRaises(ReleaseManifestError) as raised:
            generate_feed(successor, output, fixture=True)
        self.assertEqual("feed-predecessor", raised.exception.code)
        self.assertEqual(mutated, output.read_bytes())

    def test_wrong_output_name_symlink_and_formal_fixture_use_are_rejected(self) -> None:
        manifest = self.fixture.bind("android", "1")
        with self.assertRaises(ReleaseManifestError) as raised:
            generate_feed(manifest, self.root / "android/appcast.xml", fixture=True)
        self.assertEqual("feed-output", raised.exception.code)

        real = self.root / "real"
        real.mkdir()
        linked = self.root / "linked"
        linked.symlink_to(real, target_is_directory=True)
        with self.assertRaises(ReleaseManifestError) as raised:
            generate_feed(manifest, linked / "update.json", fixture=True)
        self.assertEqual("feed-path-symlink", raised.exception.code)

        with self.assertRaises(ReleaseManifestError) as raised:
            generate_feed(
                manifest,
                self.root / "formal/update.json",
                fixture=False,
            )
        self.assertEqual("native-inspector-required", raised.exception.code)

    def test_manifest_is_read_and_validated_after_feed_lock_is_held(self) -> None:
        manifest = self.fixture.bind("android", "1")
        output = self.root / "locked-validation/update.json"
        real_locked = feed_module._locked

        @contextmanager
        def mutate_when_locked(path):
            with real_locked(path):
                value = json.loads(manifest.read_text(encoding="utf-8"))
                value["feed"]["url"] = (
                    "https://superconnect.geminihe.org/updates/android/beta/update.json"
                )
                manifest.write_text(
                    json.dumps(value, indent=2, sort_keys=True) + "\n",
                    encoding="utf-8",
                )
                yield

        with mock.patch.object(
            feed_module, "_locked", side_effect=mutate_when_locked
        ):
            with self.assertRaises(ReleaseManifestError) as raised:
                generate_feed(manifest, output, fixture=True)
        self.assertEqual("wrong-channel", raised.exception.code)
        self.assertFalse(output.exists())

if __name__ == "__main__":
    unittest.main()
