#!/usr/bin/env python3
"""Split gate-runner contract tests."""

from __future__ import annotations

import os

from gate_runner_test_support import *  # noqa: F403

class SignedEvidenceValidatorTests(unittest.TestCase):
    def setUp(self) -> None:
        self.temporary = tempfile.TemporaryDirectory(prefix="sc-signed-evidence-v2-")
        self.root = Path(self.temporary.name)
        self.source_sha = "2" * 40
        self.platforms = ["macos", "harmonyos"]
        (self.root / "artifacts").mkdir()
        (self.root / "artifacts/mac.bin").write_bytes(b"mac artifact\n")
        (self.root / "artifacts/harmony.bin").write_bytes(b"harmony artifact\n")
        (self.root / "raw.log").write_bytes(b"formal signing log\n")
        self.draft = self.root / "draft.json"
        self.release = self.root / "release.json"
        write_json(self.draft, self.release_draft())
        create_manifest(self.draft, self.release)
        release_document = json.loads(self.release.read_text())
        for artifact in release_document["artifacts"]:
            platform = artifact["platform"]
            inspector = (
                EVIDENCE_VALIDATOR.inspector_binding(platform)
                if platform == "macos"
                else {
                    "inspectorId": "official-harmony-release-reinspection-v1",
                    "inspectorDigest": "b" * 64,
                }
            )
            write_json(
                self.root / f"inspection-{platform}.json",
                {
                    "contract": {"name": "superconnect.artifact-inspection", "version": 1},
                    "platform": platform,
                    "sourceSha": self.source_sha,
                    "artifactSha256": artifact["sha256"],
                    "signerSha256": artifact["signing"]["certificateSha256"],
                    "inspectorId": inspector["inspectorId"],
                    "inspectorDigest": inspector["inspectorDigest"],
                    "status": "PASS",
                },
            )
        self.bundle = self.root / "signed/mac-harmony.json"
        self.write_bundle()

    def tearDown(self) -> None:
        self.temporary.cleanup()

    def fixture_load_release(
        self, _path: Path, source_sha: str, expected_platforms: set[str]
    ) -> dict:
        release = json.loads(self.release.read_text())
        if release["release"]["gitSha"] != source_sha:
            raise RUNNER.GateContractError("release-source-sha")
        if {item["platform"] for item in release["artifacts"]} != expected_platforms:
            raise RUNNER.GateContractError("release-platform-set")
        for artifact in release["artifacts"]:
            path = self.release.parent / artifact["file"]
            if path.is_symlink():
                continue
            if hashlib.sha256(path.read_bytes()).hexdigest() != artifact["sha256"]:
                raise RUNNER.GateContractError("artifact-hash")
            if not RUNNER.SHA256_RE.fullmatch(artifact["signing"]["certificateSha256"]):
                raise RUNNER.GateContractError("signer-digest")
        return release

    def test_canonical_manifest_scopes_platform_reinspected_validator_to_mac_harmony(self) -> None:
        manifest = json.loads((ROOT / "qa/gates/release-v1.json").read_text())
        signed = {
            gate["id"]: gate["validatorId"]
            for gate in manifest["gates"]
            if gate["id"].startswith("signed-")
        }
        self.assertEqual(
            "signed-release-mac-harmony-v3", signed.pop("signed-mac-harmony")
        )
        self.assertEqual(
            {
                "signed-android": "signed-release-android-v1",
                "signed-ipados": "signed-release-ipados-v1",
                "signed-windows": "signed-release-windows-v3",
            },
            signed,
        )

    def test_windows_signed_pair_uses_cross_host_v3_validator(self) -> None:
        manifest = json.loads((ROOT / "qa/gates/release-v1.json").read_text())
        signed = next(gate for gate in manifest["gates"] if gate["id"] == "signed-windows")
        self.assertEqual("signed-release-windows-v3", signed["validatorId"])
        self.assertNotIn(
            frozenset({"macos", "windows"}),
            EVIDENCE_VALIDATOR.SUPPORTED_REINSPECTION_COMBINATIONS,
        )

    def test_ipados_signed_pair_has_dedicated_v3_reinspection_route(self) -> None:
        manifest = json.loads((ROOT / "qa/gates/release-v1.json").read_text())
        signed = next(gate for gate in manifest["gates"] if gate["id"] == "signed-ipados")
        self.assertEqual("signed-release-ipados-v1", signed["validatorId"])
        self.assertIn(
            frozenset({"macos", "ipados"}),
            EVIDENCE_VALIDATOR.SUPPORTED_REINSPECTION_COMBINATIONS,
        )
        self.assertNotEqual("signed-release-v2", signed["validatorId"])
        mutations = (
            ("platform", "macos+android"), ("stage", "signed-android"),
            ("evidenceId", "signed/android.json"), ("dependsOn", ["integration"]),
        )
        for field, value in mutations:
            candidate = json.loads(json.dumps(manifest))
            candidate_gate = next(
                gate for gate in candidate["gates"] if gate["id"] == "signed-ipados"
            )
            if field == "dependsOn":
                candidate["stages"]["signed-ipados"][field] = value
            else:
                candidate_gate[field] = value
            with self.subTest(field=field), self.assertRaises(RUNNER.GateContractError):
                RUNNER.load_manifest_bytes(json.dumps(candidate).encode())

    def artifact(self, name: str, platform: str, bundle: str, role: str) -> dict:
        markers = {
            "macos": "sc_mac_standard_composition_v1",
            "harmonyos": "sc_harmony_standard_composition_v1",
            "android": "sc_android_standard_composition_v1",
        }
        schemes = {
            "macos": "codesign", "harmonyos": "harmony-profile", "android": "android-apk"
        }
        return {
            "name": name,
            "file": f"artifacts/{name}.bin",
            "platform": platform,
            "roles": [role],
            "edition": "standard",
            "bundleId": bundle,
            "version": "1.0.0",
            "build": "1",
            "capabilities": ["authenticated-records", "tcp"],
            "productMarkers": [markers[platform]],
            "signing": {
                "scheme": schemes[platform],
                "certificateSha256": "a" * 64,
                "verified": True,
            },
        }

    def release_draft(self) -> dict:
        return {
            "release": {
                "id": "fixture-standard-1",
                "gitSha": self.source_sha,
                "dirty": False,
                "createdAtUtc": "2026-08-24T00:00:00Z",
                "version": "1.0.0",
                "build": "1",
            },
            "commercial": {
                "edition": "standard",
                "storefront": "appgallery",
                "salesModel": "paid-download",
                "currency": "CNY",
                "priceMinor": 600,
                "listingId": "fixture-listing",
            },
            "compatibility": {
                "companionCompatibilityId": "sc-core1-frame1-auth1-record1-cap1",
                "coreAbi": 1,
                "protocol": {
                    "frame": 1,
                    "auth": "SC-AUTH-v1",
                    "record": "SC-RECORD-v1",
                    "capability": 1,
                },
            },
            "artifacts": [
                self.artifact("mac", "macos", "com.superconnect.mac", "sender"),
                self.artifact("harmony", "harmonyos", "com.superconnect.pad", "receiver"),
            ],
        }

    def write_bundle(self) -> None:
        inspection_files = [
            {
                "id": "artifact-inspection-" + platform,
                "path": f"inspection-{platform}.json",
                "sha256": hashlib.sha256(
                    (self.root / f"inspection-{platform}.json").read_bytes()
                ).hexdigest(),
            }
            for platform in self.platforms
        ]
        write_json(
            self.bundle,
            {
                "contract": {"name": "superconnect.gate-evidence", "version": 1},
                "sourceSha": self.source_sha,
                "evidenceClass": "SIGNED",
                "files": [
                    {
                        "id": "release-manifest",
                        "path": self.release.relative_to(self.root).as_posix(),
                        "sha256": hashlib.sha256(self.release.read_bytes()).hexdigest(),
                    },
                    {
                        "id": "raw-log-signing",
                        "path": "raw.log",
                        "sha256": hashlib.sha256((self.root / "raw.log").read_bytes()).hexdigest(),
                    },
                    *inspection_files,
                ],
                "metadata": {
                    "platforms": self.platforms,
                    "expectedSignerSha256": {
                        platform: "a" * 64 for platform in self.platforms
                    },
                },
            },
        )

    def validate(self, platforms: list[str] | None = None) -> subprocess.CompletedProcess[bytes]:
        selected = self.platforms if platforms is None else platforms
        output = io.StringIO()
        error = io.StringIO()
        try:
            document, files = self.direct_inputs()
            for reference in document["files"]:
                path = self.root / reference["path"]
                if hashlib.sha256(path.read_bytes()).hexdigest() != reference["sha256"]:
                    raise RUNNER.GateContractError("content")
            with mock.patch.object(
                EVIDENCE_VALIDATOR, "load_release", side_effect=self.fixture_load_release
            ):
                with contextlib.redirect_stdout(output), contextlib.redirect_stderr(error):
                    code = EVIDENCE_VALIDATOR.validate_signed(
                        document, files, self.source_sha, selected
                    )
        except RUNNER.GateContractError as raised:
            code = 1
            error.write(str(raised))
        return subprocess.CompletedProcess(
            ["fixture-validator"], code, (output.getvalue() + error.getvalue()).encode()
        )

    def fixture_binding(self, platform: str) -> dict:
        return {
            "inspectorId": f"official-{platform}-fixture-reinspection-v1",
            "inspectorDigest": ("c" if platform == "macos" else "d") * 64,
        }

    def bind_fixture_receipts(self) -> dict[str, dict]:
        bindings = {platform: self.fixture_binding(platform) for platform in self.platforms}
        for platform, binding in bindings.items():
            path = self.root / f"inspection-{platform}.json"
            receipt = json.loads(path.read_text())
            receipt.update(binding)
            write_json(path, receipt)
        self.write_bundle()
        return bindings

    def direct_inputs(self) -> tuple[dict, dict[str, Path]]:
        document = json.loads(self.bundle.read_text())
        return document, EVIDENCE_VALIDATOR.file_map(document, self.root)

    def validate_direct(self, document: dict, files: dict[str, Path], **kwargs) -> int:
        with mock.patch.object(
            EVIDENCE_VALIDATOR, "load_release", side_effect=self.fixture_load_release
        ):
            return EVIDENCE_VALIDATOR.validate_signed(
                document, files, self.source_sha, self.platforms, **kwargs
            )

    @staticmethod
    def identity_for(artifact: dict) -> dict:
        identity = {
            "sha256": artifact["sha256"],
            "bundleId": artifact["bundleId"],
            "version": artifact["version"],
            "build": artifact["build"],
            "signerSha256": artifact["signing"]["certificateSha256"],
        }
        if artifact["platform"] == "harmonyos":
            identity.update({
                "versionCode": "1",
                "capabilities": artifact["capabilities"],
                "productMarkers": artifact["productMarkers"],
                "roles": artifact["roles"],
            })
        elif artifact["platform"] == "android":
            identity.update({
                "versionCode": artifact["build"],
                "capabilities": artifact["capabilities"],
                "productMarkers": artifact["productMarkers"],
                "roles": artifact["roles"],
            })
        return identity

    def test_signed_validator_reinspects_and_rejects_fake_platform_artifacts(self) -> None:
        completed = self.validate()
        self.assertEqual(1, completed.returncode, completed.stdout.decode())
        self.assertIn(b"mac-release-artifact-invalid", completed.stdout)
        self.assertNotIn(b"platform-artifact-reinspection-not-wired", completed.stdout)

    def test_trusted_parent_scrubs_pythonpath_before_mac_inspector_dispatch(self) -> None:
        with mock.patch.dict(os.environ, {"PYTHONPATH": str(self.root / "untrusted")}, clear=False):
            completed = self.validate()
        self.assertEqual(1, completed.returncode, completed.stdout.decode())
        self.assertIn(b"mac-release-artifact-invalid", completed.stdout)
        self.assertNotIn(b"code=environment", completed.stdout)

    def test_injected_platform_reinspection_can_admit_exact_bound_identities(self) -> None:
        bindings = self.bind_fixture_receipts()
        document, files = self.direct_inputs()
        release = json.loads(self.release.read_text())
        artifacts = {item["platform"]: item for item in release["artifacts"]}
        calls = []

        def reinspect(platform, path, source_sha, signer_sha256):
            calls.append((platform, path, source_sha, signer_sha256))
            return 0, self.identity_for(artifacts[platform])

        output = io.StringIO()
        with contextlib.redirect_stdout(output):
            status = self.validate_direct(
                document,
                files,
                reinspect=reinspect,
                binding_resolver=lambda platform: bindings[platform],
            )
        self.assertEqual(0, status)
        self.assertIn("executionTrust=PLATFORM_REINSPECTED", output.getvalue())
        self.assertEqual(self.platforms, [call[0] for call in calls])
        for platform, path, source_sha, signer_sha256 in calls:
            self.assertEqual((self.root / artifacts[platform]["file"]).resolve(), path)
            self.assertEqual(self.source_sha, source_sha)
            self.assertEqual("a" * 64, signer_sha256)

    def test_injected_identity_mutation_is_rejected(self) -> None:
        bindings = self.bind_fixture_receipts()
        document, files = self.direct_inputs()
        release = json.loads(self.release.read_text())
        artifacts = {item["platform"]: item for item in release["artifacts"]}

        def reinspect(platform, _path, _source_sha, _signer_sha256):
            identity = self.identity_for(artifacts[platform])
            if platform == "harmonyos":
                identity["sha256"] = "e" * 64
            return 0, identity

        with self.assertRaises(RUNNER.GateContractError) as raised:
            self.validate_direct(
                document,
                files,
                reinspect=reinspect,
                binding_resolver=lambda platform: bindings[platform],
            )
        self.assertIn("signed-reinspection-binding:harmonyos", str(raised.exception))

    def test_inspector_tool_binding_mutation_during_reinspection_is_rejected(self) -> None:
        bindings = self.bind_fixture_receipts()
        document, files = self.direct_inputs()
        release = json.loads(self.release.read_text())
        artifacts = {item["platform"]: item for item in release["artifacts"]}
        counts = {platform: 0 for platform in self.platforms}

        def binding(platform):
            counts[platform] += 1
            value = dict(bindings[platform])
            if platform == "macos" and counts[platform] > 1:
                value["inspectorDigest"] = "e" * 64
            return value

        def reinspect(platform, _path, _source_sha, _signer_sha256):
            return 0, self.identity_for(artifacts[platform])

        with self.assertRaises(RUNNER.GateContractError) as raised:
            self.validate_direct(
                document,
                files,
                reinspect=reinspect,
                binding_resolver=binding,
            )
        self.assertIn("signed-inspector-changed:macos", str(raised.exception))

    def test_missing_host_tool_blocks_after_prior_platform_reinspection(self) -> None:
        bindings = self.bind_fixture_receipts()
        document, files = self.direct_inputs()
        release = json.loads(self.release.read_text())
        artifacts = {item["platform"]: item for item in release["artifacts"]}
        calls = []

        def binding(platform):
            if platform == "harmonyos":
                raise EVIDENCE_VALIDATOR.InspectorUnavailable(platform, "fixture DevEco missing")
            return bindings[platform]

        def reinspect(platform, _path, _source_sha, _signer_sha256):
            calls.append(platform)
            return 0, self.identity_for(artifacts[platform])

        error = io.StringIO()
        with contextlib.redirect_stderr(error):
            status = self.validate_direct(
                document,
                files,
                reinspect=reinspect,
                binding_resolver=binding,
            )
        self.assertEqual(75, status)
        self.assertEqual(["macos"], calls)
        self.assertIn("platform-inspector-tool-unavailable", error.getvalue())

    def test_receipt_cannot_self_report_inspector_id_or_digest(self) -> None:
        path = self.root / "inspection-macos.json"
        original = json.loads(path.read_text())
        for field, value in (
            ("inspectorId", "self-reported-inspector"),
            ("inspectorDigest", "f" * 64),
        ):
            with self.subTest(field=field):
                mutated = dict(original)
                mutated[field] = value
                write_json(path, mutated)
                self.write_bundle()
                completed = self.validate()
                self.assertEqual(1, completed.returncode, completed.stdout.decode())
                self.assertIn(b"signed-inspector-source-binding:macos", completed.stdout)
        write_json(path, original)
        self.write_bundle()

    def test_release_artifact_symlink_is_rejected_before_platform_tools(self) -> None:
        artifact = self.root / "artifacts/harmony.bin"
        target = artifact.with_name("harmony-target.bin")
        artifact.rename(target)
        artifact.symlink_to(target.name)
        completed = self.validate()
        self.assertEqual(1, completed.returncode, completed.stdout.decode())
        self.assertIn(b"signed-release-artifact-symlink:harmonyos", completed.stdout)

    def test_release_artifact_escape_is_rejected(self) -> None:
        with self.assertRaises(RUNNER.GateContractError) as raised:
            EVIDENCE_VALIDATOR.resolve_release_artifact(
                self.release,
                {"file": "../outside.bin", "kind": "file"},
                "harmonyos",
            )
        self.assertIn("unsafe-path", str(raised.exception))

    def test_duplicate_platform_argument_is_rejected(self) -> None:
        completed = self.validate(["macos", "harmonyos", "harmonyos"])
        self.assertEqual(1, completed.returncode, completed.stdout.decode())
        self.assertIn(b"signed-platform-duplicate", completed.stdout)

    def test_signed_validator_rejects_changed_artifact_bytes(self) -> None:
        (self.root / "artifacts/harmony.bin").write_bytes(b"tampered artifact\n")
        completed = self.validate()
        self.assertEqual(1, completed.returncode)
        self.assertIn(b"artifact-hash", completed.stdout)

    def test_signed_validator_rejects_changed_signer(self) -> None:
        release = json.loads(self.release.read_text())
        release["artifacts"][0]["signing"]["certificateSha256"] = "bad"
        write_json(self.release, release)
        self.write_bundle()
        completed = self.validate()
        self.assertEqual(1, completed.returncode)
        self.assertIn(b"signer-digest", completed.stdout)

    def test_signed_validator_rejects_changed_raw_log(self) -> None:
        (self.root / "raw.log").write_bytes(b"changed log\n")
        completed = self.validate()
        self.assertEqual(1, completed.returncode)
        self.assertIn(b"content", completed.stdout)

    def test_signed_validator_rejects_release_source_mismatch(self) -> None:
        release = json.loads(self.release.read_text())
        release["release"]["gitSha"] = "3" * 40
        write_json(self.release, release)
        self.write_bundle()
        completed = self.validate()
        self.assertEqual(1, completed.returncode)
        self.assertIn(b"release-source-sha", completed.stdout)


if __name__ == "__main__":
    unittest.main()
