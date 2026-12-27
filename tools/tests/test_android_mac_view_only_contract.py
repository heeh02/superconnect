#!/usr/bin/env python3
"""Exercise Standard/root Mac branches through the real Android-Mac contract CLI."""

import argparse
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path


SOURCE_ROOT = Path(__file__).resolve().parents[2]
CHECKER = "tools/check-android-mac-view-only-contract.sh"
SOURCES = (
    "android/app/src/standard/kotlin/com/superconnect/receiver/ProductPolicy.kt",
    "android/app/src/standard/kotlin/com/superconnect/receiver/StandardSourceWorkspaceState.kt",
    "android/app/src/standard/kotlin/com/superconnect/receiver/StandardSourceDashboardView.kt",
    "mac/Sources/superconnect-app/Services/Connection/Role/MacPrivateReceiverComposition.swift",
    "mac/Tests/SuperconnectConsumerTests/MacSourcePrivateReceiverLoopbackHarness.swift",
)
COMPOSITION = SOURCES[3]


class AndroidMacViewOnlyContractTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory(prefix="sc-android-mac-contract-")
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name)
        for relative in (CHECKER, *SOURCES):
            destination = self.root / relative
            destination.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(SOURCE_ROOT / relative, destination)

    def run_checker(self, expected=None):
        result = subprocess.run(
            ["bash", str(self.root / CHECKER)], capture_output=True, text=True
        )
        output = result.stdout + result.stderr
        if expected is None:
            self.assertEqual(result.returncode, 0, output)
        else:
            self.assertNotEqual(result.returncode, 0, output)
            self.assertIn(expected, output)

    def replace(self, old, new):
        target = self.root / COMPOSITION
        source = target.read_text(encoding="utf-8")
        self.assertIn(old, source)
        target.write_text(source.replace(old, new, 1), encoding="utf-8")

    def test_real_a45_standard_and_root_variants(self):
        self.run_checker()

    def test_android_must_explain_view_only_and_capture_consent(self):
        target = self.root / SOURCES[2]
        original = target.read_text(encoding="utf-8")
        for required in ("ReceiverExperienceCopyKeys.viewOnly", "需要系统屏幕共享确认",
                         "当前仅支持查看，不会请求或启用远程控制。"):
            with self.subTest(required=required):
                target.write_text(original.replace(required, ""), encoding="utf-8")
                self.run_checker("android_standard_view_only_copy_missing")

    def test_mirror_capability_required(self):
        self.replace(".projectionExtend, .projectionMirror,", ".projectionExtend,")
        self.run_checker("mac_standard_receiver_projection_authorization_missing")

    def test_standard_intent_must_remain_view_only(self):
        target = self.root / COMPOSITION
        source = target.read_text(encoding="utf-8")
        split = source.index("#else", source.index("private static let viewOnlyIntent"))
        source = source[:split] + source[split:].replace(
            "inputPolicy: .viewOnly", "inputPolicy: .remoteControl", 1
        )
        target.write_text(source, encoding="utf-8")
        self.run_checker("mac_standard_receiver_contract_axis_mismatch")

    def test_root_intent_must_remain_remote_control(self):
        self.replace("inputPolicy: .remoteControl", "inputPolicy: .viewOnly")
        self.run_checker("mac_root_receiver_contract_axis_mismatch")

    def test_root_allow_list_must_accept_both_policies(self):
        self.replace(
            "inputPolicies: [.viewOnly, .remoteControl]",
            "inputPolicies: [.viewOnly]",
        )
        self.run_checker("mac_root_receiver_product_profile_mismatch")

    def test_standard_profile_must_remain_exact(self):
        self.replace(
            "PortableCapabilityIntentProductProfile(exact: .init(viewOnlyIntent))",
            "PortableCapabilityIntentProductProfile(localRoles: [.sink], "
            "sourceTopologies: [.mirror], sinkPresentations: [.windowed], "
            "inputPolicies: [.viewOnly], transportPreferences: [.reliable], "
            "topologies: [.direct])",
        )
        self.run_checker("mac_standard_receiver_product_profile_not_exact")


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--root", type=Path, default=SOURCE_ROOT)
    arguments, rest = parser.parse_known_args()
    SOURCE_ROOT = arguments.root.resolve()
    unittest.main(argv=[__file__, *rest])
