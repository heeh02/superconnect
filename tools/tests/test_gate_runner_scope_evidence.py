#!/usr/bin/env python3
"""Split gate-runner contract tests."""

import tempfile

from gate_runner_test_support import *  # noqa: F403

class GateRunnerScopeEvidenceTests(GateRunnerFixture):  # noqa: F405
    def test_three_field_or_self_reported_evidence_is_rejected(self) -> None:
        value = manifest(
            [command_gate("integration-pass", "integration"), evidence_gate("signed-proof", "signed")]
        )
        source_sha = self.commit_manifest(value)
        path = self.evidence / "signed/signed-proof.json"
        write_json(
            path,
            {"sourceSha": source_sha, "evidenceClass": "SIGNED", "status": "PASS"},
        )
        output = self.next_output()
        code, _stdout, _stderr = self.call(*self.formal_args(source_sha, "signed", output))
        self.assertEqual(1, code)
        result = json.loads((output / "result.json").read_text())
        signed = next(item for item in result["gates"] if item["id"] == "signed-proof")
        self.assertEqual("FAIL", signed["status"])
        self.assertEqual("evidence-invalid", signed["reasonCode"])

    def test_validator_exit_codes_map_to_four_gate_statuses(self) -> None:
        gate = command_gate("status", "integration")
        for exit_code, expected in ((0, "PASS"), (1, "FAIL"), (73, "NOT_EXECUTED"), (75, "BLOCKED")):
            with self.subTest(exit_code=exit_code):
                output = self.next_output()
                output.mkdir()
                detail, internal_error = RUNNER.execute_argv(
                    self.repo,
                    output,
                    gate,
                    [sys.executable, "-c", f"raise SystemExit({exit_code})"],
                )
                self.assertEqual(expected, detail["status"])
                self.assertFalse(internal_error)
                self.assertRegex(detail["log"]["path"], r"^logs/[0-9a-f]{64}\.log$")

    def test_formal_target_uses_dependency_closure_and_reports_every_gate(self) -> None:
        value = manifest(
            [
                command_gate("integration-pass", "integration"),
                command_gate("signed-blocked", "signed", 75),
                command_gate("store-pass", "store"),
            ]
        )
        source_sha = self.commit_manifest(value)
        output = self.next_output()
        code, _stdout, _stderr = self.call(*self.formal_args(source_sha, "signed", output))
        self.assertEqual(1, code)
        result = json.loads((output / "result.json").read_text())
        self.assertEqual(["integration-pass", "signed-blocked"], result["selectedGateIds"])
        self.assertEqual(3, len(result["gates"]))
        self.assertEqual("BLOCKED", result["acceptanceStatus"])
        store = next(item for item in result["gates"] if item["id"] == "store-pass")
        self.assertEqual("NOT_EXECUTED", store["status"])
        self.assertEqual("outside-acceptance-closure", store["reasonCode"])

    def test_empty_required_manifest_and_empty_acceptance_cannot_pass(self) -> None:
        value = manifest([command_gate("optional", "integration", required=False)])
        with self.assertRaisesRegex(RUNNER.GateContractError, "no-required-gates"):
            RUNNER.load_manifest_bytes((json.dumps(value) + "\n").encode())
        self.assertEqual("FAIL", RUNNER.acceptance_status([], authoritative=True))

    def test_evidence_root_and_children_reject_traversal_and_symlinks(self) -> None:
        with self.assertRaisesRegex(RUNNER.GateContractError, "unsafe-path"):
            RUNNER.safe_relative("../escape.json", "fixture")
        real = self.base / "real-evidence"
        real.mkdir()
        linked = self.base / "linked-evidence"
        linked.symlink_to(real, target_is_directory=True)
        with self.assertRaisesRegex(RUNNER.GateContractError, "symlink"):
            RUNNER.validate_external_root(self.repo, linked, "evidence-root")
        outside = self.base / "outside.bin"
        outside.write_bytes(b"outside")
        child = self.evidence / "child.bin"
        child.symlink_to(outside)
        with self.assertRaisesRegex(RUNNER.GateContractError, "symlink"):
            RUNNER.resolve_external_file(self.evidence, "child.bin", "evidence-child")

    def test_output_is_append_only_and_receipt_verifier_detects_log_tamper(self) -> None:
        source_sha = self.commit_manifest(manifest())
        output = self.next_output()
        code, _stdout, _stderr = self.call(*self.formal_args(source_sha, "integration", output))
        self.assertEqual(0, code)
        result = RUNNER.verify_receipt(
            self.repo, output / "result.json", expected_target="integration"
        )
        self.assertEqual("PASS", result["acceptanceStatus"])
        code, _stdout, stderr = self.call(*self.formal_args(source_sha, "integration", output))
        self.assertEqual(64, code)
        self.assertIn("output-directory-already-exists", stderr)
        runner_copy = output / "runner.py"
        runner_raw = runner_copy.read_bytes()
        runner_copy.write_bytes(b"tampered runner")
        with self.assertRaisesRegex(RUNNER.GateContractError, "runner-hash"):
            RUNNER.verify_receipt(
                self.repo, output / "result.json", expected_target="integration"
            )
        runner_copy.write_bytes(runner_raw)
        log = next(item["log"] for item in result["gates"] if "log" in item)
        (output / log["path"]).write_bytes(b"tampered")
        with self.assertRaisesRegex(RUNNER.GateContractError, "content"):
            RUNNER.verify_receipt(
                self.repo, output / "result.json", expected_target="integration"
            )

    def test_receipt_is_self_reported_and_target_scoped(self) -> None:
        source_sha = self.commit_manifest(manifest())
        output = self.next_output()
        code, _stdout, stderr = self.call(
            *self.formal_args(source_sha, "integration", output)
        )
        self.assertEqual(0, code, stderr)
        original = RUNNER.verify_receipt(
            self.repo,
            output / "result.json",
            expected_target="integration",
        )
        self.assertEqual("SELF_REPORTED", original["executionTrust"])
        self.assertEqual(
            "WORKTREE_WITH_UNTRUSTED_CACHE", original["executionIsolation"]
        )
        self.assertEqual("TARGET_CLOSURE", original["scope"])
        self.assertEqual(
            "formal-target-closure-evaluation", original["acceptanceReason"]
        )
        try:
            import jsonschema
        except ImportError:
            self.skipTest("jsonschema is required for receipt schema validation")
        schema = json.loads(
            (ROOT / "qa/contracts/gate-result-v2.schema.json").read_text(
                encoding="utf-8"
            )
        )
        jsonschema.Draft202012Validator.check_schema(schema)
        jsonschema.Draft202012Validator(schema).validate(original)
        with self.assertRaisesRegex(RUNNER.GateContractError, "expected-target"):
            RUNNER.verify_receipt(
                self.repo,
                output / "result.json",
                expected_target="store-all",
            )

        for field, forged_value, error in (
            ("executionTrust", "ATTESTED", "execution-trust"),
            ("executionIsolation", "CLEAN_ROOM", "execution-isolation"),
            ("scope", "FULL_MANIFEST", "authority"),
        ):
            with self.subTest(field=field):
                forged = copy.deepcopy(original)
                forged[field] = forged_value
                write_json(output / "result.json", forged)
                with self.assertRaisesRegex(RUNNER.GateContractError, error):
                    RUNNER.verify_receipt(
                        self.repo,
                        output / "result.json",
                        expected_target="integration",
                    )

    def test_receipt_rejects_schema_invalid_top_level_and_nested_types(self) -> None:
        source_sha = self.commit_manifest(manifest())
        output = self.next_output()
        code, _stdout, stderr = self.call(
            *self.formal_args(source_sha, "integration", output)
        )
        self.assertEqual(0, code, stderr)
        original = RUNNER.verify_receipt(
            self.repo,
            output / "result.json",
            expected_target="integration",
        )
        mutations = (
            ("product", "vip", "gate-result-product"),
            ("authoritative", "yes", "invalid-boolean"),
            ("runId", "x", "gate-result-run-id"),
            ("startedAt", "not-a-date", "started-at:invalid-date-time"),
            ("finishedAt", "not-a-date", "finished-at:invalid-date-time"),
            ("finishedAt", "2000-01-01T00:00:00+00:00", "time-order"),
            ("evaluatedSourceSha", "not-a-sha", "gate-result-source"),
            ("scope", "ALL", "gate-result-scope"),
            ("executionTrust", "ATTESTED", "execution-trust"),
            ("executionIsolation", "CLEAN_ROOM", "execution-isolation"),
            ("manifestSha256", "x", "manifest-sha256:invalid-sha256"),
            ("runnerSha256", "x", "runner-sha256:invalid-sha256"),
            ("schemaVersion", 2.0, "schema-version"),
            ("worktreeDirty", 0, "invalid-boolean"),
        )
        for field, value, error in mutations:
            with self.subTest(field=field):
                forged = copy.deepcopy(original)
                forged[field] = value
                write_json(output / "result.json", forged)
                with self.assertRaisesRegex(RUNNER.GateContractError, error):
                    RUNNER.verify_receipt(
                        self.repo,
                        output / "result.json",
                        expected_target="integration",
                    )

        for field, value in (("required", 1), ("selected", 1)):
            with self.subTest(nested_field=field):
                forged = copy.deepcopy(original)
                forged["gates"][0][field] = value
                write_json(output / "result.json", forged)
                with self.assertRaisesRegex(RUNNER.GateContractError, "invalid-boolean"):
                    RUNNER.verify_receipt(
                        self.repo,
                        output / "result.json",
                        expected_target="integration",
                    )

        forged = copy.deepcopy(original)
        forged["gates"][0]["unexpected"] = True
        write_json(output / "result.json", forged)
        with self.assertRaisesRegex(RUNNER.GateContractError, r"gates\[0\]:keys"):
            RUNNER.verify_receipt(
                self.repo,
                output / "result.json",
                expected_target="integration",
            )


class EvidenceTrustBoundaryTests(unittest.TestCase):
    @staticmethod
    def descriptor(metadata, evidence_class, files):
        return {
            "contract": {"name": "superconnect.gate-evidence", "version": 1},
            "sourceSha": "2" * 40,
            "evidenceClass": evidence_class,
            "metadata": metadata,
            "files": [
                {"id": identifier, "path": path.name, "sha256": "a" * 64}
                for identifier, path in files.items()
            ],
        }

    def test_store_remains_blocked_after_all_local_checks_pass(self) -> None:
        files = {
            "raw-log-store": Path("raw.log"),
            "release-manifest-harmonyos": Path("release.json"),
        }
        with tempfile.TemporaryDirectory() as directory:
            for action in ("acceptance", "install", "upgrade"):
                receipt = Path(directory) / (action + ".json")
                receipt.write_text(json.dumps({"action": action}), encoding="utf-8")
                files[f"store-{action}-harmonyos"] = receipt
            document = self.descriptor({"platforms": ["harmonyos"]}, "STORE", files)
            output = io.StringIO()
            with (
                mock.patch.object(EVIDENCE_VALIDATOR, "load_release", return_value={}),
                contextlib.redirect_stderr(output),
            ):
                for key in ("store-acceptance-harmonyos", "store-install-harmonyos",
                            "store-upgrade-harmonyos"):
                    incomplete = dict(files)
                    del incomplete[key]
                    with self.assertRaisesRegex(EVIDENCE_VALIDATOR.runner.GateContractError, "missing"):
                        EVIDENCE_VALIDATOR.validate_store(
                            document, incomplete, "2" * 40, ["harmonyos"], Path(directory)
                        )
                code = EVIDENCE_VALIDATOR.validate_store(
                    document, files, "2" * 40, ["harmonyos"], Path(directory)
                )
        self.assertEqual(75, code)
        self.assertIn("independent-review-missing", output.getvalue())
        self.assertIn("executionTrust=SELF_REPORTED", output.getvalue())

    def test_device_local_validator_blocks_without_independent_review(self) -> None:
        files = {
            "raw-log-device": Path("raw.log"),
            "release-manifest": Path("release.json"),
            "device-evidence": Path("device.json"),
        }
        document = self.descriptor(
            {"platform": "harmonyos", "requirePresented": True}, "DEVICE", files
        )
        output = io.StringIO()
        with (
            mock.patch.object(EVIDENCE_VALIDATOR, "load_release", return_value={}),
            mock.patch.object(EVIDENCE_VALIDATOR, "run_checked", return_value=0),
            contextlib.redirect_stderr(output),
        ):
            code = EVIDENCE_VALIDATOR.validate_device(
                document, files, "2" * 40, "harmonyos", True
            )
        self.assertEqual(75, code)
        self.assertIn("independent-review-missing", output.getvalue())
        self.assertIn("executionTrust=SELF_REPORTED", output.getvalue())

    def test_harmony_optical_sidecars_are_all_or_none_and_forwarded(self) -> None:
        files = {
            "raw-log-device": Path("raw.log"), "release-manifest": Path("release.json"),
            "device-evidence": Path("device.json"),
            "optical-presentation-evidence": Path("optical.json"),
            "optical-camera-video": Path("camera.mp4"),
            "optical-observer-tool": Path("observer"),
            "optical-observer-output": Path("observer-output.json"),
            "optical-time-sync-calibration": Path("time-sync.json"),
            "optical-reviewer-attestation": Path("attestation.json"),
            "optical-reviewer-signature": Path("attestation.sig"),
        }
        document = self.descriptor(
            {"platform": "harmonyos", "requirePresented": True}, "DEVICE", files
        )
        blocked = io.StringIO()
        with (
            mock.patch.object(EVIDENCE_VALIDATOR, "load_release", return_value={}),
            mock.patch.object(EVIDENCE_VALIDATOR, "run_checked", return_value=0) as checked,
            contextlib.redirect_stderr(blocked),
        ):
            code = EVIDENCE_VALIDATOR.validate_device(
                document, files, "2" * 40, "harmonyos", True
            )
        self.assertEqual(75, code)
        self.assertIn("independent-review-missing", blocked.getvalue())
        argv = checked.call_args.args[0]
        for flag in (
            "--optical-evidence", "--optical-video", "--optical-observer-tool",
            "--optical-observer-output", "--optical-reviewer-attestation",
            "--optical-time-sync-calibration", "--optical-reviewer-signature",
        ):
            self.assertIn(flag, argv)
        incomplete = dict(files)
        del incomplete["optical-reviewer-signature"]
        with mock.patch.object(EVIDENCE_VALIDATOR, "load_release", return_value={}):
            with self.assertRaises(RUNNER.GateContractError) as caught:
                EVIDENCE_VALIDATOR.validate_device(
                    document, incomplete, "2" * 40, "harmonyos", True
                )
        self.assertIn("device-optical-file-set", str(caught.exception))



if __name__ == "__main__":
    unittest.main()  # noqa: F405
