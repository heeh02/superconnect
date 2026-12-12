#!/usr/bin/env python3
"""Checks for Android DEX ownership and packaged manifest restrictions."""

from __future__ import annotations

import sys
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tools"))

from android_manifest_contract import ManifestContractError, parse_xmltree  # noqa: E402
from android_dex_inspection import (  # noqa: E402
    AndroidDexInspectionError,
    parse_dexdump_all_strings,
    parse_dexdump_class_methods,
)


def class_dump(descriptor: str, direct: tuple[str, ...], virtual: tuple[str, ...] = ()) -> str:
    lines = [
        "Class #1            -",
        f"  Class descriptor  : '{descriptor}'",
        "  Access flags      : 0x0011 (PUBLIC FINAL)",
        "  Static fields     -",
        "    #0              :",
        "      name          : 'INSTANCE'",
        "  Direct methods    -",
    ]
    for index, method in enumerate(direct):
        lines.extend((f"    #{index}              :", f"      name          : '{method}'"))
    lines.append("  Virtual methods   -")
    for index, method in enumerate(virtual):
        lines.extend((f"    #{index}              :", f"      name          : '{method}'"))
    lines.append("  source_file_idx   : 1 (Fixture.kt)")
    return "\n".join(lines) + "\n"


class AndroidManifestSecurityTests(unittest.TestCase):
    TREE = """E: manifest
  A: package="com.superconnect.receiver"
    E: application
      A: android:allowBackup=false
        E: service
          A: android:name="com.superconnect.receiver.StandardControlAccessibilityService"
          A: android:permission="android.permission.BIND_ACCESSIBILITY_SERVICE"
          A: android:enabled=false
        E: service
          A: android:name="com.superconnect.receiver.StandardMediaProjectionService"
          A: android:exported=false
          A: android:stopWithTask=true
          A: android:foregroundServiceType=0x00000020
"""

    def test_packaged_standard_safety_flags_are_owned_by_the_right_component(self) -> None:
        self.assertEqual("com.superconnect.receiver", parse_xmltree(self.TREE)[0])
        for old, replacement, reason in (
            ("allowBackup=false", "allowBackup=true", "artifact_pairing_backup"),
            ("enabled=false", "enabled=true", "artifact_internal_control_service"),
            ("enabled=false", "unused=false", "artifact_internal_control_service"),
            ("BIND_ACCESSIBILITY_SERVICE", "OTHER", "artifact_internal_control_service"),
            ("exported=false", "exported=true", "artifact_projection_service"),
            ("stopWithTask=true", "stopWithTask=false", "artifact_projection_service"),
            ("0x00000020", "0x00000000", "artifact_projection_service"),
        ):
            with self.subTest(old=old), self.assertRaisesRegex(ManifestContractError, reason):
                parse_xmltree(self.TREE.replace(old, replacement))


class AndroidDexClassMethodTests(unittest.TestCase):
    def test_only_dex_string_table_rows_are_product_authority(self) -> None:
        output = (
            "random binary-like text: vip �<!\n"
            "string[0001] - 'Superconnect'\n"
            "string[0002] - 'StandardSourceSessionNative'\n"
        )

        self.assertEqual(
            {"Superconnect", "StandardSourceSessionNative"},
            parse_dexdump_all_strings(output),
        )

    def test_returns_methods_owned_by_exact_descriptor(self) -> None:
        output = class_dump(
            "Lcom/superconnect/protocol/AuthNative;",
            ("<clinit>", "<init>", "nativeVerifyProof"),
            ("verify",),
        )

        classes = parse_dexdump_class_methods(output)

        self.assertEqual(
            {"<clinit>", "<init>", "nativeVerifyProof", "verify"},
            classes["Lcom/superconnect/protocol/AuthNative;"],
        )
        self.assertNotIn("INSTANCE", classes["Lcom/superconnect/protocol/AuthNative;"])

    def test_method_on_another_class_does_not_satisfy_owner(self) -> None:
        output = class_dump("Lexample/AuthNative;", ("nativeVerifyProof",)) + class_dump(
            "Lcom/superconnect/protocol/AuthNative;", ("<init>",)
        )

        classes = parse_dexdump_class_methods(output)

        self.assertNotIn(
            "nativeVerifyProof", classes["Lcom/superconnect/protocol/AuthNative;"]
        )

    def test_duplicate_descriptor_is_rejected_across_dex_outputs(self) -> None:
        output = class_dump("Lexample/Duplicate;", ("first",)) * 2

        with self.assertRaisesRegex(AndroidDexInspectionError, "duplicate class descriptor"):
            parse_dexdump_class_methods(output)

    def test_malformed_method_name_row_is_rejected(self) -> None:
        output = class_dump("Lexample/Owner;", ("method",)).replace(
            "      name          : 'method'", "      name: method"
        )

        with self.assertRaisesRegex(AndroidDexInspectionError, "malformed method name row"):
            parse_dexdump_class_methods(output)


if __name__ == "__main__":
    unittest.main()
