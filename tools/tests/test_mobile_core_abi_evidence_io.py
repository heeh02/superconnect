#!/usr/bin/env python3
"""Shared mobile run-envelope and evidence publication contract tests."""

from __future__ import annotations

import json
import os
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock


ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tools"))

from mobile_core_abi_product_behavior import (  # noqa: E402
    MAX_RUN_ENVELOPE_BYTES, MobileProductBehaviorError, build_evidence,
    parse_run_envelope_bytes, publish_evidence, validate_run_envelope)


SHA = {key: str(index) * 64 for index, key in enumerate((
    "manifest", "target", "runner", "outer", "member"), 1)}


def observer(platform: str, architecture: str = "arm64") -> dict:
    vector = json.loads((ROOT / "qa/contracts/core-abi-behavior-v1.vector.json").read_text())
    return {
        "contract": vector["probeContract"],
        "platform": platform,
        "architecture": architecture,
        "observations": vector["observations"],
    }


def run(platform: str, nonce: str = "8" * 64, started: int = 10) -> dict:
    return {
        "contract": {"name": "superconnect.mobile-core-abi-run-envelope", "version": 1},
        "nonce": nonce,
        "startedMonotonicNs": started,
        "finishedMonotonicNs": started + 5,
        "observer": observer(platform),
    }


def encoded(value: dict) -> bytes:
    return json.dumps(value, ensure_ascii=False, allow_nan=False,
                      separators=(",", ":")).encode("utf-8") + b"\n"


def evidence(platform: str = "android") -> dict:
    suffix = ".apk" if platform == "android" else ".hap"
    manifest = {
        "name": "android-standard" if platform == "android" else "harmony-standard",
        "file": "artifacts/%s/superconnect-standard-%s%s" % (
            platform, SHA["outer"], suffix
        ),
        "kind": "file",
        "sha256": SHA["outer"],
        "edition": "standard",
    }
    membership = {
        "kind": "android-apk-zip-member" if platform == "android" else "harmony-hap-native-library",
        "memberPath": "lib/arm64-v8a/libsuperconnect_wire.so" if platform == "android" else "libs/arm64-v8a/libsuperconnect.so",
        "outerSha256": SHA["outer"],
        "memberSha256": SHA["member"],
    }
    device_run = {
        "runEnvelope": run(platform),
        "deviceLibrarySha256Before": SHA["member"],
        "deviceLibrarySha256After": SHA["member"],
        "deviceRunnerSha256Before": SHA["runner"],
        "deviceRunnerSha256After": SHA["runner"],
    }
    return build_evidence(
        platform=platform, release_id="fixture-release",
        release_manifest_sha256=SHA["manifest"], target_sha256=SHA["target"],
        runner_sha256=SHA["runner"], manifest_artifact=manifest,
        membership=membership, device_run=device_run)


class MobileCoreAbiEvidenceIoTests(unittest.TestCase):
    def assert_code(self, code: str, callback, *args, **kwargs) -> None:
        with self.assertRaises(MobileProductBehaviorError) as caught:
            callback(*args, **kwargs)
        self.assertEqual(code, caught.exception.code, caught.exception)

    def test_run_value_is_nonce_platform_architecture_and_uint64_bound(self) -> None:
        document = run("android")
        self.assertEqual(document, validate_run_envelope(
            document, expected_platform="android", expected_nonce="8" * 64))
        x86 = run("android")
        x86["observer"]["architecture"] = "x86_64"
        self.assert_code("run-observer", validate_run_envelope, x86,
                         expected_platform="android", expected_nonce="8" * 64)
        self.assertEqual(x86, validate_run_envelope(
            x86, expected_platform="android", expected_nonce="8" * 64,
            expected_architecture="x86_64"))
        wrong_platform = run("harmonyos")
        self.assert_code("run-observer", validate_run_envelope, wrong_platform,
                         expected_platform="android", expected_nonce="8" * 64)
        for field, value in (("startedMonotonicNs", True), ("startedMonotonicNs", 0),
                             ("finishedMonotonicNs", 10), ("finishedMonotonicNs", 1 << 64)):
            invalid = run("android")
            invalid[field] = value
            self.assert_code("run-time", validate_run_envelope, invalid,
                             expected_platform="android", expected_nonce="8" * 64)

    def test_raw_run_is_strict_canonical_single_line_json(self) -> None:
        document = run("harmonyos")
        payload = encoded(document)
        self.assertEqual(document, parse_run_envelope_bytes(
            payload, expected_platform="harmonyos", expected_nonce="8" * 64))
        duplicate = payload.replace(b'"nonce":', b'"nonce":"' + b"8" * 64 + b'","nonce":', 1)
        nested_duplicate = payload.replace(b'"architecture":"arm64"', b'"architecture":"arm64","architecture":"arm64"')
        cases = (
            ("run-size", b""),
            ("run-size", bytearray(payload)),
            ("run-size", b" " * (MAX_RUN_ENVELOPE_BYTES + 1)),
            ("run-json", b'"\xff"\n'),
            ("run-json", payload.replace(b'"startedMonotonicNs":10', b'"startedMonotonicNs":NaN')),
            ("run-duplicate-key", duplicate),
            ("run-duplicate-key", nested_duplicate),
            ("run-line", payload[:-1]),
            ("run-line", payload + b"\n"),
            ("run-line", json.dumps(document, indent=2).encode() + b"\n"),
        )
        for code, raw in cases:
            with self.subTest(code=code):
                self.assert_code(code, parse_run_envelope_bytes, raw,
                                 expected_platform="harmonyos", expected_nonce="8" * 64)
        self.assert_code("run-nonce", parse_run_envelope_bytes, payload,
                         expected_platform="harmonyos", expected_nonce="9" * 64)
        for expected_nonce in (None, 7, "", "8" * 63):
            self.assert_code("run-nonce", parse_run_envelope_bytes, payload,
                             expected_platform="harmonyos", expected_nonce=expected_nonce)

    def test_build_is_one_common_android_harmony_shape_and_validates_relations(self) -> None:
        for platform in ("android", "harmonyos"):
            with self.subTest(platform=platform):
                document = evidence(platform)
                self.assertEqual(platform, document["platform"])
                self.assertEqual(["standard"], [item["manifestArtifact"]["edition"]
                                                for item in document["artifacts"]])
        invalid = evidence()
        invalid["artifacts"].append(dict(invalid["artifacts"][0]))
        self.assert_code("standard-artifact", publish_evidence, invalid, Path("unused"))

    def test_publish_validates_then_prepares_checks_and_publishes_once(self) -> None:
        document = evidence()
        calls = []

        class Publication:
            def __init__(self, output, raw): pass
            def __enter__(self):
                calls.append("prepared")
                return self
            def publish(self): calls.append("published")
            def __exit__(self, *unused): calls.append("closed")

        with mock.patch("mobile_core_abi_product_behavior.PreparedPublication", Publication):
            self.assertEqual(document, publish_evidence(
                document, Path("unused"),
                before_publish=lambda: calls.append("checked"),
            ))
        self.assertEqual(["prepared", "checked", "published", "closed"], calls)

    def test_native_publication_obeys_host_and_no_replace_contracts(self) -> None:
        document = evidence()
        build_dir = ROOT / ".build"
        build_dir.mkdir(exist_ok=True)
        with tempfile.TemporaryDirectory(dir=build_dir) as directory:
            output = Path(directory) / "evidence.json"
            if os.name != "nt" and sys.platform != "darwin":
                # Unsupported POSIX hosts must reject before staging or final checks.
                self.assert_code(
                    "platform-host", publish_evidence, document, output,
                    before_publish=lambda: self.fail("unexpected publication callback"),
                )
                self.assertEqual([], list(output.parent.iterdir()))
                return
            with self.assertRaisesRegex(RuntimeError, "final check"):
                publish_evidence(
                    document, output,
                    before_publish=lambda: (_ for _ in ()).throw(RuntimeError("final check")),
                )
            self.assertFalse(output.exists())
            self.assertEqual(document, publish_evidence(document, output))
            raw = output.read_bytes()
            self.assertEqual(json.loads(raw), document)
            self.assertEqual(raw, json.dumps(document, ensure_ascii=False, allow_nan=False,
                                              separators=(",", ":"), sort_keys=True).encode() + b"\n")
            self.assert_code("output-exists", publish_evidence, document, output)
            self.assertEqual(raw, output.read_bytes())


if __name__ == "__main__":
    unittest.main()
