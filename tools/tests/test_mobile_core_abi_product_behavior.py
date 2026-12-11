#!/usr/bin/env python3
"""Semantic acceptance tests for the Standard mobile product evidence contract."""

from __future__ import annotations

import copy
import json
import sys
import tempfile
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]
TOOLS = ROOT / "tools"
if str(TOOLS) not in sys.path:
    sys.path.insert(0, str(TOOLS))

from mobile_core_abi_product_behavior import (  # noqa: E402
    BINDING_SCOPE,
    CONTRACT,
    MAX_EVIDENCE_BYTES,
    MobileProductBehaviorError,
    load_evidence,
    parse_evidence_bytes,
    validate_evidence,
)


VECTOR_PATH = ROOT / "qa/contracts/core-abi-behavior-v1.vector.json"
SCHEMA_PATH = ROOT / "qa/contracts/mobile-core-abi-product-behavior-v2.schema.json"
SHA = {
    "manifest": "a" * 64,
    "target": "b" * 64,
    "runner": "c" * 64,
    "outer": "d" * 64,
    "member": "e" * 64,
}


def observer(platform: str) -> dict:
    vector = json.loads(VECTOR_PATH.read_text(encoding="utf-8"))
    return {
        "contract": copy.deepcopy(vector["probeContract"]),
        "platform": platform,
        "architecture": "arm64",
        "observations": copy.deepcopy(vector["observations"]),
    }


def evidence(platform: str, *, nested_harmony: bool = False) -> dict:
    if platform == "android":
        name, suffix = "android-standard", ".apk"
        kind, member_path = (
            "android-apk-zip-member",
            "lib/arm64-v8a/libsuperconnect_wire.so",
        )
    elif nested_harmony:
        name, suffix = "harmony-standard", ".app"
        kind, member_path = (
            "harmony-app-hap-native-library",
            "entry-standard.hap!/libs/arm64-v8a/libsuperconnect.so",
        )
    else:
        name, suffix = "harmony-standard", ".hap"
        kind, member_path = (
            "harmony-hap-native-library",
            "libs/arm64-v8a/libsuperconnect.so",
        )
    run = {
        "contract": {
            "name": "superconnect.mobile-core-abi-run-envelope",
            "version": 1,
        },
        "nonce": "2" * 64,
        "startedMonotonicNs": 100,
        "finishedMonotonicNs": 110,
        "observer": observer(platform),
    }
    artifact = {
        "manifestArtifact": {
            "name": name,
            "file": "artifacts/%s/superconnect-standard-%s%s"
            % (platform, SHA["outer"], suffix),
            "kind": "file",
            "sha256": SHA["outer"],
            "edition": "standard",
        },
        "membership": {
            "kind": kind,
            "memberPath": member_path,
            "outerSha256": SHA["outer"],
            "memberSha256": SHA["member"],
        },
        "deviceRun": {
            "runEnvelope": run,
            "deviceLibrarySha256Before": SHA["member"],
            "deviceLibrarySha256After": SHA["member"],
            "deviceRunnerSha256Before": SHA["runner"],
            "deviceRunnerSha256After": SHA["runner"],
        },
    }
    return {
        "contract": dict(CONTRACT),
        "bindingScope": BINDING_SCOPE,
        "platform": platform,
        "releaseId": "fixture-release-1",
        "releaseManifestSha256": SHA["manifest"],
        "targetSha256": SHA["target"],
        "runner": {"sha256": SHA["runner"], "architecture": "arm64"},
        "artifacts": [artifact],
    }


class MobileProductBehaviorTests(unittest.TestCase):
    def assert_code(self, expected: str, callback, *args) -> None:
        with self.assertRaises(MobileProductBehaviorError) as caught:
            callback(*args)
        self.assertEqual(expected, caught.exception.code, caught.exception)

    def test_accepts_android_and_both_harmony_outer_forms(self) -> None:
        for name, document in (
            ("android", evidence("android")),
            ("harmony-hap", evidence("harmonyos")),
            ("harmony-app", evidence("harmonyos", nested_harmony=True)),
        ):
            with self.subTest(name=name):
                self.assertEqual(document, validate_evidence(copy.deepcopy(document)))

    def test_requires_exact_root_artifact_run_and_envelope_fields(self) -> None:
        paths = (
            ((), "root-fields"),
            (("runner",), "runner-fields"),
            (("artifacts", 0), "artifact-fields"),
            (("artifacts", 0, "deviceRun"), "device-run-fields"),
            (("artifacts", 0, "deviceRun", "runEnvelope"), "run-fields"),
        )
        for path, code in paths:
            document = evidence("android")
            target = document
            for part in path:
                target = target[part]
            target["extra"] = True
            with self.subTest(path=path):
                self.assert_code(code, validate_evidence, document)

    def test_bytes_parser_is_bounded_utf8_json_and_duplicate_key_strict(self) -> None:
        document = evidence("android")
        encoded = json.dumps(document, separators=(",", ":")).encode("utf-8")
        self.assertEqual(document, parse_evidence_bytes(encoded))
        duplicate = encoded.replace(
            b'"platform":"android",',
            b'"platform":"android","platform":"android",',
            1,
        )
        nested_duplicate = encoded.replace(
            b'"architecture":"arm64","observations":',
            b'"architecture":"arm64","architecture":"arm64","observations":',
            1,
        )
        self.assert_code("duplicate-key", parse_evidence_bytes, duplicate)
        self.assert_code("duplicate-key", parse_evidence_bytes, nested_duplicate)
        self.assert_code("evidence-size", parse_evidence_bytes, b"")
        self.assert_code(
            "evidence-size", parse_evidence_bytes, b" " * (MAX_EVIDENCE_BYTES + 1)
        )
        self.assert_code("evidence-json", parse_evidence_bytes, b'"\xff"')
        self.assert_code("evidence-json", parse_evidence_bytes, b'{"x":NaN}')

    def test_load_uses_same_bounded_semantic_acceptance(self) -> None:
        build_root = ROOT / ".build"
        build_root.mkdir(exist_ok=True)
        with tempfile.TemporaryDirectory(
            prefix="sc-mobile-product-contract-", dir=build_root
        ) as directory:
            path = Path(directory) / "evidence.json"
            document = evidence("harmonyos")
            path.write_text(json.dumps(document) + "\n", encoding="utf-8")
            self.assertEqual(document, load_evidence(path))
            path.write_bytes(b"{" + b" " * MAX_EVIDENCE_BYTES)
            self.assert_code("snapshot-size", load_evidence, path)

    def test_run_time_platform_architecture_and_vector_are_authoritative(self) -> None:
        cases = []
        for field, value in (
            ("startedMonotonicNs", 0),
            ("startedMonotonicNs", True),
            ("finishedMonotonicNs", 100),
            ("finishedMonotonicNs", 1 << 64),
        ):
            invalid = evidence("android")
            invalid["artifacts"][0]["deviceRun"]["runEnvelope"][field] = value
            cases.append(("run-time", invalid))
        wrong_platform = evidence("android")
        wrong_platform["artifacts"][0]["deviceRun"]["runEnvelope"]["observer"][
            "platform"
        ] = "harmonyos"
        cases.append(("run-observer", wrong_platform))
        wrong_arch = evidence("android")
        wrong_arch["artifacts"][0]["deviceRun"]["runEnvelope"]["observer"][
            "architecture"
        ] = "x86_64"
        cases.append(("run-observer", wrong_arch))
        wrong_vector = evidence("android")
        wrong_vector["artifacts"][0]["deviceRun"]["runEnvelope"]["observer"][
            "observations"
        ]["abiVersion"] = 99
        cases.append(("run-observer", wrong_vector))
        for code, document in cases:
            with self.subTest(code=code):
                self.assert_code(code, validate_evidence, document)

    def test_exactly_one_standard_artifact_is_required(self) -> None:
        for artifacts in ([], evidence("android")["artifacts"] * 2):
            document = evidence("android")
            document["artifacts"] = artifacts
            self.assert_code("standard-artifact", validate_evidence, document)
        for field, value, code in (
            ("edition", "free", "edition"),
            ("name", "android-free", "manifest-artifact-name"),
            ("file", "free.apk", "content-addressed-artifact"),
        ):
            document = evidence("android")
            document["artifacts"][0]["manifestArtifact"][field] = value
            self.assert_code(code, validate_evidence, document)

    def test_membership_and_device_hash_binding_are_exact(self) -> None:
        cases = []
        wrong_kind = evidence("android")
        wrong_kind["artifacts"][0]["membership"]["kind"] = "harmony-hap-native-library"
        cases.append(("membership-kind", wrong_kind))
        wrong_path = evidence("android")
        wrong_path["artifacts"][0]["membership"]["memberPath"] = (
            "lib/x86_64/libsuperconnect_wire.so"
        )
        cases.append(("membership-path", wrong_path))
        bad_outer = evidence("android")
        bad_outer["artifacts"][0]["membership"]["outerSha256"] = "0" * 64
        cases.append(("membership-hash", bad_outer))
        bad_library = evidence("android")
        bad_library["artifacts"][0]["deviceRun"]["deviceLibrarySha256After"] = "0" * 64
        cases.append(("device-library-hash", bad_library))
        bad_runner = evidence("android")
        bad_runner["artifacts"][0]["deviceRun"]["deviceRunnerSha256Before"] = "0" * 64
        cases.append(("device-runner-hash", bad_runner))
        for code, document in cases:
            with self.subTest(code=code):
                self.assert_code(code, validate_evidence, document)

    def test_harmony_nested_member_path_is_portable_and_exact(self) -> None:
        for path in (
            "../entry.hap!/libs/arm64-v8a/libsuperconnect.so",
            "entry.HAP!/libs/arm64-v8a/libsuperconnect.so",
            "/entry.hap!/libs/arm64-v8a/libsuperconnect.so",
        ):
            document = evidence("harmonyos", nested_harmony=True)
            document["artifacts"][0]["membership"]["memberPath"] = path
            self.assert_code("membership-path", validate_evidence, document)

    def test_schema_is_structural_only_and_semantics_close_hash_relation(self) -> None:
        schema = json.loads(SCHEMA_PATH.read_text(encoding="utf-8"))
        self.assertIn("structural-only", schema["$comment"])
        self.assertIn("semantic", schema["$comment"])
        try:
            import jsonschema
            from referencing import Registry, Resource
        except ImportError:
            self.skipTest("jsonschema/referencing are required")
        behavior_schema = json.loads(
            (ROOT / "qa/contracts/core-abi-behavior-v1.schema.json").read_text(
                encoding="utf-8"
            )
        )
        registry = Registry().with_resources(
            [
                (schema["$id"], Resource.from_contents(schema)),
                (behavior_schema["$id"], Resource.from_contents(behavior_schema)),
            ]
        )
        validator = jsonschema.Draft202012Validator(schema, registry=registry)
        valid = evidence("android")
        validator.validate(valid)
        wrong_name = copy.deepcopy(valid)
        wrong_name["artifacts"][0]["manifestArtifact"]["name"] = "android-free"
        with self.assertRaises(jsonschema.ValidationError):
            validator.validate(wrong_name)
        detached = copy.deepcopy(valid)
        detached["artifacts"][0]["membership"]["outerSha256"] = "0" * 64
        validator.validate(detached)
        self.assert_code("membership-hash", validate_evidence, detached)


if __name__ == "__main__":
    unittest.main()
