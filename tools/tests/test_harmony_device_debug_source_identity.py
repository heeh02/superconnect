#!/usr/bin/env python3
"""Source+Receiver identity regressions for private Harmony debug HAP inspection."""

import sys
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tools"))

from harmony_device_debug.contracts import (  # noqa: E402
    DEBUG_CAPABILITIES,
    DEBUG_ROLES,
    DebugBuildError,
)
from harmony_device_debug.signing import (  # noqa: E402
    DEBUG_SECURE_MODULE_EVIDENCE,
    DEBUG_SECURE_NATIVE_EVIDENCE,
    DEBUG_REQUIRED_NATIVE_SYMBOLS,
    DEBUG_SOURCE_MODULE_EVIDENCE,
    DEBUG_SOURCE_NATIVE_EVIDENCE,
    _inspect_debug_module,
    _inspect_debug_native_source,
)
from harmony_release_archive import (  # noqa: E402
    CAPABILITY_INTENT_CODEC_CALLS,
    COMMON_MODULE_EVIDENCE,
    HARMONY_AUTHENTICATED_RECORD_MARKER,
    HARMONY_PRODUCT_MARKER,
    RECORD_NAPI_CALLS,
    REQUIRED_NATIVE_SYMBOLS,
    STANDARD_MODULE_EVIDENCE,
)


def encoded(values: tuple[bytes, ...]) -> bytes:
    return b"\0".join(values) + b"\0"


class HarmonyDeviceDebugSourceIdentityTests(unittest.TestCase):
    def test_debug_identity_declares_the_packaged_source_and_receiver(self) -> None:
        self.assertEqual(("receiver", "sender"), DEBUG_ROLES)
        self.assertEqual(
            (
                "authenticated-records", "tcp-receiver", "udp-receiver",
                "tcp-source", "view-only-source",
            ),
            DEBUG_CAPABILITIES,
        )
        self.assertNotIn(
            "sc_harmony_authenticated_records_active_marker_v1",
            DEBUG_REQUIRED_NATIVE_SYMBOLS,
        )
        self.assertIn(
            "sc_harmony_secure_connection_active_marker_v1",
            DEBUG_REQUIRED_NATIVE_SYMBOLS,
        )
        self.assertEqual(len(REQUIRED_NATIVE_SYMBOLS) + 1, len(DEBUG_REQUIRED_NATIVE_SYMBOLS))
        self.assertIn("sc_commercial_grant_verify_v1", DEBUG_REQUIRED_NATIVE_SYMBOLS)

    def test_module_requires_each_source_owner_and_capture_entry(self) -> None:
        common = (
            *COMMON_MODULE_EVIDENCE,
            *CAPABILITY_INTENT_CODEC_CALLS,
            *DEBUG_SECURE_MODULE_EVIDENCE,
            HARMONY_PRODUCT_MARKER,
            HARMONY_AUTHENTICATED_RECORD_MARKER,
            *STANDARD_MODULE_EVIDENCE,
        )
        _inspect_debug_module(encoded((*common, *DEBUG_SOURCE_MODULE_EVIDENCE)))
        for missing in DEBUG_SOURCE_MODULE_EVIDENCE:
            with self.subTest(missing=missing.decode("ascii")):
                with self.assertRaisesRegex(DebugBuildError, "artifact-identity-binding"):
                    _inspect_debug_module(encoded((*common, *(
                        value for value in DEBUG_SOURCE_MODULE_EVIDENCE if value != missing
                    ))))

    def test_module_requires_combined_secure_connection_record_routing(self) -> None:
        common = (
            *COMMON_MODULE_EVIDENCE,
            *CAPABILITY_INTENT_CODEC_CALLS,
            HARMONY_PRODUCT_MARKER,
            HARMONY_AUTHENTICATED_RECORD_MARKER,
            *STANDARD_MODULE_EVIDENCE,
            *DEBUG_SOURCE_MODULE_EVIDENCE,
        )
        for missing in DEBUG_SECURE_MODULE_EVIDENCE:
            with self.subTest(missing=missing.decode("ascii")):
                with self.assertRaisesRegex(DebugBuildError, "artifact-identity-binding"):
                    _inspect_debug_module(encoded((*common, *(
                        value for value in DEBUG_SECURE_MODULE_EVIDENCE if value != missing
                    ))))
        with self.assertRaisesRegex(DebugBuildError, "artifact-identity-binding"):
            _inspect_debug_module(encoded((*common, *DEBUG_SECURE_MODULE_EVIDENCE,
                *RECORD_NAPI_CALLS)))

    def test_native_library_requires_source_video_and_capture_descriptors(self) -> None:
        required = tuple(dict.fromkeys(
            (*DEBUG_SOURCE_NATIVE_EVIDENCE, *DEBUG_SECURE_NATIVE_EVIDENCE)
        ))
        _inspect_debug_native_source(encoded(required))
        for missing in required:
            with self.subTest(missing=missing.decode("ascii")):
                with self.assertRaisesRegex(DebugBuildError, "artifact-identity-binding"):
                    _inspect_debug_native_source(encoded(tuple(
                        value for value in required if value != missing
                    )))
        with self.assertRaisesRegex(DebugBuildError, "artifact-identity-binding"):
            _inspect_debug_native_source(encoded((*required, *RECORD_NAPI_CALLS)))


if __name__ == "__main__":
    unittest.main()
