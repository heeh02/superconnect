#!/usr/bin/env python3
"""Failure-injection tests for the offline HarmonyOS listing-material pack."""

from __future__ import annotations

import copy
import binascii
import hashlib
import importlib.util
import json
import subprocess
import sys
import tempfile
import unittest
import struct
import zlib
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]
TOOLS = ROOT / "tools"
sys.path.insert(0, str(TOOLS))
CHECKER_PATH = TOOLS / "check-harmony-listing-submission.py"
SPEC = importlib.util.spec_from_file_location("harmony_listing_submission_checker", CHECKER_PATH)
if SPEC is None or SPEC.loader is None:
    raise RuntimeError("Harmony listing checker unavailable")
CHECKER = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(CHECKER)

from harmony_listing_media import (  # noqa: E402
    MediaValidationError,
    inspect_image,
    scan_truthfulness,
    validate_media_manifest,
)


PACK = ROOT / "release/submission/mac-harmony/harmony/template-v1.json"
PACK_DIR = PACK.parent
SOURCE_SHA = "a" * 40
ARTIFACT_SHA = "b" * 64


def png_chunk(kind: bytes, payload: bytes) -> bytes:
    return (struct.pack(">I", len(payload)) + kind + payload +
            struct.pack(">I", binascii.crc32(kind + payload) & 0xFFFFFFFF))


def png_bytes(red: int) -> bytes:
    ihdr = struct.pack(">IIBBBBB", 1, 1, 8, 6, 0, 0, 0)
    pixels = b"\x00" + bytes((red, 0, 0, 255))
    return (b"\x89PNG\r\n\x1a\n" + png_chunk(b"IHDR", ihdr) +
            png_chunk(b"IDAT", zlib.compress(pixels)) + png_chunk(b"IEND", b""))


class HarmonyListingSubmissionTests(unittest.TestCase):
    def setUp(self) -> None:
        self.temporary = tempfile.TemporaryDirectory(prefix="sc-harmony-listing-")
        self.temp = Path(self.temporary.name)

    def tearDown(self) -> None:
        self.temporary.cleanup()

    def json(self, path: Path):
        return json.loads(path.read_text(encoding="utf-8"))

    def assert_code(self, code: str, action) -> None:
        with self.assertRaises((CHECKER.ListingError, MediaValidationError)) as caught:
            action()
        self.assertEqual(code, caught.exception.code)

    def test_committed_pack_is_claim_free_template_and_ready_is_blocked(self) -> None:
        self.assertEqual("TEMPLATE", CHECKER.verify_submission(PACK))
        with self.assertRaises(CHECKER.ListingBlocked) as caught:
            CHECKER.verify_submission(PACK, require_offline_ready=True)
        self.assertEqual("not-offline-ready", caught.exception.code)
        top = self.json(PACK)
        self.assertEqual("TEMPLATE", top["status"])
        self.assertIsNone(top["source"]["gitSha"])
        self.assertIsNone(top["artifact"]["sha256"])
        self.assertEqual("NOT_EXECUTED", top["source"]["evidenceStatus"])
        self.assertEqual("NOT_EXECUTED", top["artifact"]["evidenceStatus"])
        self.assertNotIn("submissionReady", json.dumps(top))
        self.assertNotIn("pendingEvidence", json.dumps(top))
        self.assertNotIn('"claims"', json.dumps(top))

    def test_authority_is_official_only_blocked_and_contains_no_guessed_values(self) -> None:
        authority_path = PACK_DIR / "media-spec-authority-v1.json"
        authority = self.json(authority_path)
        self.assertIsNone(CHECKER.validate_authority(authority))
        self.assertEqual("BLOCKED", authority["status"])
        for source in authority["officialSources"]:
            self.assertTrue(source["url"].startswith("https://developer.huawei.com/"))
        screenshot = authority["exactSpecifications"]["screenshots"]
        icon = authority["exactSpecifications"]["icon"]
        self.assertTrue(all(value is None for value in screenshot.values()))
        self.assertTrue(all(value is None for value in icon.values()))
        guessed = copy.deepcopy(authority)
        guessed["exactSpecifications"]["screenshots"]["minimumCount"] = 3
        self.assert_code("authority-guessed", lambda: CHECKER.validate_authority(guessed))

        forged = copy.deepcopy(authority)
        forged["status"] = "VERIFIED"
        exact = forged["exactSpecifications"]
        exact["status"] = "VERIFIED"
        exact["reasonCode"] = None
        exact["screenshots"] = {
            "minimumCount": 5, "maximumCount": 5,
            "allowedDimensionsPixels": [[1920, 1080]],
            "allowedFormats": ["PNG"], "maximumBytes": 10_000_000,
        }
        exact["icon"] = {
            "required": True,
            "allowedDimensionsPixels": [[512, 512]],
            "allowedFormats": ["PNG"], "maximumBytes": 1_000_000,
        }
        with self.assertRaises(CHECKER.ListingBlocked) as caught:
            CHECKER.validate_authority(forged)
        self.assertEqual("authority-external-review-required", caught.exception.code)

    def test_review_notes_require_every_binding_and_procedure(self) -> None:
        binding = self.json(PACK_DIR / "review-notes-binding-v1.template.json")
        notes = (ROOT / binding["notesPath"]).read_text(encoding="utf-8")
        CHECKER.validate_review_notes(binding, notes, "TEMPLATE", None, None)
        missing_heading = notes.replace("## 断开与本地退出", "## removed", 1)
        self.assert_code(
            "review-heading",
            lambda: CHECKER.validate_review_notes(binding, missing_heading, "TEMPLATE", None, None),
        )
        missing_value = notes.replace("<BLOCKED_COMPANION_SHA256>", "", 1)
        self.assert_code(
            "review-placeholder",
            lambda: CHECKER.validate_review_notes(binding, missing_value, "TEMPLATE", None, None),
        )
        legacy_prices = notes.replace("CNY 28.00", "CNY 6.00").replace(
            "CNY 68.00", "CNY 66.00"
        )
        self.assert_code(
            "review-commercial-legacy-price",
            lambda: CHECKER.validate_review_notes(
                binding, legacy_prices, "TEMPLATE", None, None
            ),
        )
        purchase_open = notes.replace("新购买保持关闭", "新购买已经开放")
        self.assert_code(
            "review-commercial-premature-purchase",
            lambda: CHECKER.validate_review_notes(
                binding, purchase_open, "TEMPLATE", None, None
            ),
        )
        contradictory_open = notes + "\n新购买现已开放。\n"
        self.assert_code(
            "review-commercial-premature-purchase",
            lambda: CHECKER.validate_review_notes(
                binding, contradictory_open, "TEMPLATE", None, None
            ),
        )
        for wording in ("新购买现在开放", "立即开放购买", "AppGallery 购买已经开放"):
            with self.subTest(wording=wording):
                self.assert_code(
                    "review-commercial-premature-purchase",
                    lambda wording=wording: CHECKER.validate_review_notes(
                        binding, notes + "\n" + wording + "。\n", "TEMPLATE", None, None
                    ),
                )
        chinese_legacy = notes + "\n当前价为 6 元和 66 元。\n"
        self.assert_code(
            "review-commercial-legacy-price",
            lambda: CHECKER.validate_review_notes(
                binding, chinese_legacy, "TEMPLATE", None, None
            ),
        )
        contradiction = notes + "\n另有 Free VIP、CNY 67 与自动 续费。\n"
        self.assert_code(
            "review-commercial-contradiction",
            lambda: CHECKER.validate_review_notes(binding, contradiction, "TEMPLATE", None, None),
        )

    def test_personal_data_false_media_claims_and_unverified_direction_fail(self) -> None:
        cases = {
            "Review address 192.168.1.42": "personal-network",
            "deviceId 123456": "personal-identifier",
            "超低延迟投屏": "unverified-claim",
            "HarmonyOS-to-Mac capture": "unverified-direction",
            "fake screenshot": "fake-media",
            "<BLOCKED_SOURCE_SHA>": "placeholder-offline-ready",
        }
        for text, code in cases.items():
            with self.subTest(text=text):
                self.assert_code(code, lambda text=text: scan_truthfulness(
                    text, "fixture", allow_placeholders=False
                ))

    def test_public_urls_reject_reserved_numeric_alias_and_secret_forms(self) -> None:
        for url in (
            "https://example.com/privacy",
            "https://files.example.com/privacy",
            "https://0177.0.0.1/privacy",
            "https://127.1/privacy",
            "https://0x7f.0.0.1/privacy",
            "https://good.example.co/support?token=ghs_ABCDEF",
            "https://bad_.superconnect.cn/support",
        ):
            with self.subTest(url=url):
                self.assert_code("url", lambda url=url: CHECKER.https_url(url, "fixture"))

    def test_fake_screenshot_is_not_accepted_as_an_image(self) -> None:
        fake = self.temp / "fake.png"
        fake.write_bytes(b"not a screenshot")
        self.assert_code("image-format", lambda: inspect_image(fake))
        truncated_png = self.temp / "truncated.png"
        truncated_png.write_bytes(b"\x89PNG\r\n\x1a\n\x00\x00\x00\rIHDR" + b"\x00" * 9)
        self.assert_code("image-structure", lambda: inspect_image(truncated_png))
        truncated_jpeg = self.temp / "truncated.jpg"
        truncated_jpeg.write_bytes(b"\xff\xd8\xff\xc0\x00\x07\x08\x00\x03\x00\x02")
        self.assert_code("image-format", lambda: inspect_image(truncated_jpeg))

        trailing = self.temp / "trailing-secret.png"
        trailing.write_bytes(png_bytes(1) + b"-----BEGIN PRIVATE KEY-----SECRET")
        self.assert_code("image-structure", lambda: inspect_image(trailing))

        metadata = self.temp / "metadata.png"
        clean = png_bytes(2)
        iend = png_chunk(b"IEND", b"")
        metadata.write_bytes(clean[:-len(iend)] + png_chunk(b"tEXt", b"GPS=22.3,114.2") + iend)
        self.assert_code("image-metadata", lambda: inspect_image(metadata))

    def make_ready_media(self):
        manifest = self.json(PACK_DIR / "media-manifest-v1.template.json")
        manifest["status"] = "OFFLINE_READY"
        manifest["sourceSha"] = SOURCE_SHA
        manifest["artifactSha256"] = ARTIFACT_SHA
        for index, slot in enumerate(manifest["slots"]):
            png = png_bytes(index)
            digest = hashlib.sha256(png).hexdigest()
            name = "%s-%s.png" % (slot["slotId"], digest)
            (self.temp / name).write_bytes(png)
            slot.update({
                "status": "LOCAL_FILE", "orientation": "PORTRAIT",
                "captureMethod": "physical-device-screenshot",
                "captureProvenance": "NOT_EXECUTED", "file": name,
                "format": "PNG", "widthPixels": 1, "heightPixels": 1,
                "sourceSha": SOURCE_SHA, "artifactSha256": ARTIFACT_SHA,
                "rawSha256": digest,
            })
            slot["device"].update({"class": "tablet", "model": "Review Tablet", "osVersion": "fixture"})
        rules = {
            "minimumCount": 5, "maximumCount": 5,
            "allowedDimensionsPixels": [[1, 1]], "allowedFormats": ["PNG"],
            "maximumBytes": 1024,
        }
        return manifest, rules

    def test_media_hash_source_and_slot_drift_fail(self) -> None:
        manifest, rules = self.make_ready_media()
        validate_media_manifest(
            manifest, self.temp, "OFFLINE_READY", SOURCE_SHA, ARTIFACT_SHA, rules
        )

        source_drift = copy.deepcopy(manifest)
        source_drift["slots"][0]["sourceSha"] = "c" * 40
        self.assert_code("media-binding", lambda: validate_media_manifest(
            source_drift, self.temp, "OFFLINE_READY", SOURCE_SHA, ARTIFACT_SHA, rules
        ))

        hash_drift = copy.deepcopy(manifest)
        first = hash_drift["slots"][0]
        first["rawSha256"] = "0" * 64
        first["file"] = "%s-%s.png" % (first["slotId"], first["rawSha256"])
        (self.temp / first["file"]).write_bytes(
            (self.temp / manifest["slots"][0]["file"]).read_bytes()
        )
        self.assert_code("media-hash", lambda: validate_media_manifest(
            hash_drift, self.temp, "OFFLINE_READY", SOURCE_SHA, ARTIFACT_SHA, rules
        ))

        slot_drift = copy.deepcopy(manifest)
        slot_drift["slots"][1]["scenario"] = "idle"
        self.assert_code("media-scenarios", lambda: validate_media_manifest(
            slot_drift, self.temp, "OFFLINE_READY", SOURCE_SHA, ARTIFACT_SHA, rules
        ))

    def test_declared_media_format_must_match_decoded_format(self) -> None:
        manifest, rules = self.make_ready_media()
        rules["allowedFormats"] = ["PNG", "JPEG"]
        first = manifest["slots"][0]
        original = self.temp / first["file"]
        first["format"] = "JPEG"
        first["file"] = "%s-%s.jpg" % (first["slotId"], first["rawSha256"])
        (self.temp / first["file"]).write_bytes(original.read_bytes())
        self.assert_code("media-format", lambda: validate_media_manifest(
            manifest, self.temp, "OFFLINE_READY", SOURCE_SHA, ARTIFACT_SHA, rules
        ))

    def test_placeholder_or_legacy_ready_state_cannot_become_offline_ready(self) -> None:
        top = self.json(PACK)
        legacy = copy.deepcopy(top)
        legacy["status"] = "READY"
        legacy_path = self.temp / "legacy-ready.json"
        legacy_path.write_text(json.dumps(legacy), encoding="utf-8")
        self.assert_code("pack-contract", lambda: CHECKER.verify_submission(legacy_path))

        incomplete = copy.deepcopy(top)
        incomplete["status"] = "OFFLINE_READY"
        incomplete_path = self.temp / "incomplete.json"
        incomplete_path.write_text(json.dumps(incomplete), encoding="utf-8")
        self.assert_code("offline-ready-evidence", lambda: CHECKER.verify_submission(incomplete_path))

        declared = copy.deepcopy(top)
        declared["status"] = "OFFLINE_READY"
        declared["source"] = {"gitSha": SOURCE_SHA, "evidenceStatus": "DECLARED"}
        declared["artifact"] = {"sha256": ARTIFACT_SHA, "evidenceStatus": "DECLARED"}
        declared["readiness"]["mediaFiles"] = "LOCAL_COMPLETE"
        declared_path = self.temp / "declared.json"
        declared_path.write_text(json.dumps(declared), encoding="utf-8")
        self.assert_code("source-pin", lambda: CHECKER.verify_submission(declared_path))

        self.assert_code(
            "external-evidence-required",
            lambda: CHECKER.verify_submission(PACK, require_ready=True),
        )

    def test_permission_worksheet_is_bound_to_profile_and_source(self) -> None:
        worksheet = self.json(PACK_DIR / "permissions-privacy-worksheet-v1.json")
        CHECKER.validate_worksheet(worksheet, ROOT, "TEMPLATE", None)
        drift = copy.deepcopy(worksheet)
        drift["rows"][0]["sourceBindings"][0]["anchors"][0] = "missing.permission.anchor"
        self.assert_code(
            "source-anchor", lambda: CHECKER.validate_worksheet(drift, ROOT, "TEMPLATE", None)
        )

    def test_background_capture_permission_is_disclosed_and_source_bound(self) -> None:
        worksheet = self.json(PACK_DIR / "permissions-privacy-worksheet-v1.json")
        capture = next(row for row in worksheet["rows"] if row["id"] == "screen-capture")
        permission = "ohos.permission.KEEP_BACKGROUND_RUNNING"
        self.assertIn(permission, capture["permissionNames"])
        self.assertIn("system task cancellation", capture["userControl"])
        self.assertNotIn("backgrounding the app stops capture", capture["userControl"])
        self.assertTrue(any(binding["path"].endswith("/SourceBackgroundTaskOwner.ets")
                            for binding in capture["sourceBindings"]))
        CHECKER.validate_worksheet(worksheet, ROOT, "TEMPLATE", None)
        capture["permissionNames"].remove(permission)
        self.assert_code(
            "worksheet-row", lambda: CHECKER.validate_worksheet(worksheet, ROOT, "TEMPLATE", None)
        )

    def test_cli_reports_template_and_blocked_offline_ready(self) -> None:
        checked = subprocess.run(
            [sys.executable, str(CHECKER_PATH), "--pack", str(PACK)],
            check=False, capture_output=True, text=True,
        )
        self.assertEqual(0, checked.returncode, checked.stdout + checked.stderr)
        self.assertIn("status=TEMPLATE", checked.stdout)
        blocked = subprocess.run(
            [sys.executable, str(CHECKER_PATH), "--pack", str(PACK), "--require-offline-ready"],
            check=False, capture_output=True, text=True,
        )
        self.assertEqual(75, blocked.returncode, blocked.stdout + blocked.stderr)
        self.assertIn("not-offline-ready", blocked.stderr)


if __name__ == "__main__":
    unittest.main()
