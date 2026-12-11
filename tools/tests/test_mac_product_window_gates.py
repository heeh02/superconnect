#!/usr/bin/env python3
"""Exercise the real Mac window/navigation gate CLIs against owned temporary sources."""
import argparse
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

SOURCE_ROOT = Path(__file__).resolve().parents[2]
LIFECYCLE = "tools/check-mac-single-window-lifecycle.sh"
NAVIGATION = "tools/check-mac-dashboard-navigation.sh"
MIRROR = "mac/Sources/superconnect-app/Views/MacPrivateReceiverMirrorWindow.swift"
ONBOARDING = "mac/Sources/superconnect-app/Views/OnboardingView.swift"
COPY = "mac/Sources/superconnect-app/Views/MacReceiverExperienceCopy.swift"
KEYS = "mac/Sources/SuperconnectDesignSystem/ReceiverDisplayModeContract.generated.swift"


class MacProductWindowGates(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory(prefix="sc-mac-window-gates-")
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name)
        shutil.copytree(SOURCE_ROOT / "mac/Sources", self.root / "mac/Sources")
        (self.root / "tools").mkdir()
        for gate in (LIFECYCLE, NAVIGATION):
            shutil.copyfile(SOURCE_ROOT / gate, self.root / gate)

    def gate(self, path, expected=None):
        result = subprocess.run(["bash", str(self.root / path)], capture_output=True, text=True)
        output = result.stdout + result.stderr
        if expected is None:
            self.assertEqual(result.returncode, 0, output)
        else:
            self.assertNotEqual(result.returncode, 0, output)
            self.assertIn(expected, output)

    def replace(self, path, old, new):
        target = self.root / path
        text = target.read_text()
        self.assertIn(old, text)
        target.write_text(text.replace(old, new))

    def test_real_main_mirror_and_navigation(self):
        self.gate(LIFECYCLE)
        self.gate(NAVIGATION)

    def test_unowned_window_entry_is_rejected(self):
        extra = self.root / "mac/Sources/superconnect-app/UnownedWindow.swift"
        for expression, reason in (
            ("NSWindow()", "mac_product_window_constructor_count"),
            ("NSPanel()", "mac_unowned_window_path_present"),
            ("WindowGroup", "mac_unowned_window_path_present"),
            ("openWindow()", "mac_unowned_window_path_present"),
        ):
            with self.subTest(expression=expression):
                extra.write_text(expression + "\n")
                self.gate(LIFECYCLE, reason)
        extra.unlink()

    def test_mirror_delegate_is_required(self):
        self.replace(MIRROR, "window.delegate = self", "")
        self.gate(LIFECYCLE, "mac_mirror_lifecycle_proof_missing")

    def test_mirror_must_not_stop_whole_service(self):
        # Retain the valid peer-Stop call to prove the prohibition is not just a missing token.
        target = self.root / MIRROR
        target.write_text(target.read_text() + "\nservice?.stop()\n")
        self.gate(LIFECYCLE, "mac_mirror_close_must_not_stop_service")

    def test_receiver_escape_requires_its_action(self):
        self.replace(ONBOARDING, "action: onReturnToReceiver", "action: {}")
        self.gate(NAVIGATION, "receiver escape action is missing")

    def test_receiver_escape_requires_known_copy_key(self):
        self.replace(KEYS, 'case receiveScreen = "receiveScreen"', "")
        self.gate(NAVIGATION, "unknown generated copy key")

    def test_receiver_escape_requires_copy_consumer(self):
        self.replace(COPY, "case .receiveScreen:", "case .unknown:")
        self.gate(NAVIGATION, "no native copy consumer")

    def test_defer_keyboard_escape_is_required(self):
        self.replace(ONBOARDING, ".keyboardShortcut(.cancelAction)", "")
        self.gate(NAVIGATION, "defer keyboard escape is missing")


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--root", type=Path, default=SOURCE_ROOT)
    arguments, rest = parser.parse_known_args()
    SOURCE_ROOT = arguments.root.resolve()
    unittest.main(argv=[__file__, *rest])
