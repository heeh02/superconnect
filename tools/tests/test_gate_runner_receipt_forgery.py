#!/usr/bin/env python3
"""Split gate-runner contract tests."""

from gate_runner_test_support import *  # noqa: F403


def mac_harmony_reinspection_manifest() -> dict:
    return {
        "schemaVersion": 2,
        "id": "fixture.mac-harmony-reinspection.v2",
        "product": "standard",
        "stages": {
            "integration": {"dependsOn": []},
            "local-mac-harmony": {"dependsOn": ["integration"]},
            "signed-mac-harmony": {"dependsOn": ["local-mac-harmony"]},
        },
        "gates": [
            command_gate("integration-pass", "integration"),
            command_gate("local-mac-harmony-pass", "local-mac-harmony"),
            {
                "id": "signed-mac-harmony",
                "owner": "release-engineering",
                "platform": "macos+harmonyos",
                "stage": "signed-mac-harmony",
                "required": True,
                "kind": "evidence",
                "evidenceId": "signed/mac-harmony.json",
                "evidenceClass": "SIGNED",
                "validatorId": "signed-release-mac-harmony-v3",
                "validatorArgv": [
                    "python3",
                    "tools/gates/validate_evidence.py",
                    "signed",
                    "--bundle",
                    "{evidencePath}",
                    "--evidence-root",
                    "{evidenceRoot}",
                    "--source-sha",
                    "{sourceSha}",
                    "--platforms",
                    "macos,harmonyos",
                ],
                "requires": {"commands": ["python3"]},
                "timeoutSeconds": 1800,
            },
        ],
    }


class GateRunnerReceiptForgeryTests(GateRunnerFixture):  # noqa: F405
    def test_verify_cli_requires_expected_target_and_labels_structure_only(self) -> None:
        source_sha = self.commit_manifest(manifest())
        output = self.next_output()
        code, _stdout, stderr = self.call(
            *self.formal_args(source_sha, "integration", output)
        )
        self.assertEqual(0, code, stderr)
        with contextlib.redirect_stderr(io.StringIO()):
            with self.assertRaises(SystemExit):
                RUNNER.build_parser().parse_args(
                    ["verify", "--receipt", str(output / "result.json")]
                )
        code, stdout, stderr = self.call(
            "verify",
            "--receipt",
            str(output / "result.json"),
            "--expected-target",
            "integration",
        )
        self.assertEqual(0, code, stderr)
        self.assertIn("gate-receipt-structure-valid", stdout)
        self.assertIn("executionTrust=SELF_REPORTED", stdout)
        self.assertNotIn("attest", stdout.lower())

    def test_forged_formal_pass_without_execution_facts_is_rejected(self) -> None:
        source_sha = self.commit_manifest(
            manifest([command_gate("integration-fails", "integration", 99)])
        )
        output = self.next_output()
        code, _stdout, _stderr = self.call(
            *self.formal_args(source_sha, "integration", output)
        )
        self.assertEqual(1, code)
        genuine = RUNNER.verify_receipt(
            self.repo, output / "result.json", expected_target="integration"
        )
        self.assertEqual("FAIL", genuine["acceptanceStatus"])

        forged = copy.deepcopy(genuine)
        gate = forged["gates"][0]
        gate["status"] = "PASS"
        gate["reasonCode"] = "process-passed"
        for key in ("argv", "argvSha256", "durationMilliseconds", "log"):
            gate.pop(key, None)
        forged["acceptanceStatus"] = "PASS"
        forged["runStatus"] = "COMPLETE"
        write_json(output / "result.json", forged)
        with self.assertRaisesRegex(RUNNER.GateContractError, "execution-missing"):
            RUNNER.verify_receipt(
                self.repo, output / "result.json", expected_target="integration"
            )

    def test_command_pass_execution_fields_are_required_and_bound(self) -> None:
        source_sha = self.commit_manifest(
            manifest([command_gate("integration-pass", "integration")])
        )
        output = self.next_output()
        code, _stdout, _stderr = self.call(
            *self.formal_args(source_sha, "integration", output)
        )
        self.assertEqual(0, code)
        original = RUNNER.verify_receipt(
            self.repo, output / "result.json", expected_target="integration"
        )
        gate = original["gates"][0]
        self.assertEqual(0, gate["exitCode"])
        self.assertTrue(gate["argv"])
        self.assertEqual(
            hashlib.sha256(RUNNER.canonical_json(gate["argv"])).hexdigest(),
            gate["argvSha256"],
        )

        for field in ("exitCode", "argv", "argvSha256", "durationMilliseconds", "log"):
            with self.subTest(deleted=field):
                tampered = copy.deepcopy(original)
                tampered["gates"][0].pop(field)
                write_json(output / "result.json", tampered)
                with self.assertRaises(RUNNER.GateContractError):
                    RUNNER.verify_receipt(
                        self.repo, output / "result.json", expected_target="integration"
                    )

        mutations = {
            "exitCode": 99,
            "argv": [sys.executable, "-c", "raise SystemExit(99)"],
            "argvSha256": "0" * 64,
        }
        for field, value in mutations.items():
            with self.subTest(tampered=field):
                tampered = copy.deepcopy(original)
                tampered["gates"][0][field] = value
                write_json(output / "result.json", tampered)
                with self.assertRaises(RUNNER.GateContractError):
                    RUNNER.verify_receipt(
                        self.repo, output / "result.json", expected_target="integration"
                    )

    def test_evidence_process_statuses_require_descriptor_validator_and_execution(self) -> None:
        for exit_code, expected_status in ((0, "PASS"), (75, "BLOCKED"), (73, "NOT_EXECUTED")):
            with self.subTest(exit_code=exit_code):
                value = manifest(
                    [
                        command_gate("integration-pass", "integration"),
                        evidence_gate("signed-proof", "signed", exit_code),
                    ]
                )
                source_sha = self.commit_manifest(value)
                self.descriptor("signed-proof", source_sha)
                output = self.next_output()
                code, _stdout, _stderr = self.call(
                    *self.formal_args(source_sha, "signed", output)
                )
                self.assertEqual(0 if exit_code == 0 else 1, code)
                original = RUNNER.verify_receipt(
                    self.repo,
                    output / "result.json",
                    expected_target="signed",
                    evidence_root=self.evidence,
                )
                gate = next(item for item in original["gates"] if item["id"] == "signed-proof")
                self.assertEqual(expected_status, gate["status"])
                self.assertEqual(exit_code, gate["exitCode"])
                self.assertTrue(
                    {
                        "validatorId", "validatorDigest", "validatorSourcePath",
                        "validatorSourceSha256", "validatorDependencyTrust", "evidence",
                        "argv", "argvSha256", "log",
                    }
                    <= set(gate)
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
                jsonschema.Draft202012Validator(schema).validate(original)
                for field in (
                    "validatorId", "validatorDigest", "validatorSourcePath",
                    "validatorSourceSha256", "validatorDependencyTrust", "evidence",
                    "exitCode", "argv", "argvSha256", "durationMilliseconds", "log",
                ):
                    tampered = copy.deepcopy(original)
                    target = next(
                        item for item in tampered["gates"] if item["id"] == "signed-proof"
                    )
                    target.pop(field)
                    write_json(output / "result.json", tampered)
                    with self.assertRaises(RUNNER.GateContractError):
                        RUNNER.verify_receipt(
                            self.repo,
                            output / "result.json",
                            expected_target="signed",
                            evidence_root=self.evidence,
                        )

    def test_self_reported_signed_or_store_validator_cannot_fail_open(self) -> None:
        value = manifest(
            [
                command_gate("integration-pass", "integration"),
                evidence_gate(
                    "signed-proof",
                    "signed",
                    0,
                    validator_id="signed-release-v2",
                ),
            ]
        )
        source_sha = self.commit_manifest(value)
        self.descriptor("signed-proof", source_sha)
        output = self.next_output()
        code, _stdout, _stderr = self.call(
            *self.formal_args(source_sha, "signed", output)
        )
        self.assertEqual(1, code)
        original = RUNNER.verify_receipt(
            self.repo,
            output / "result.json",
            expected_target="signed",
            evidence_root=self.evidence,
        )
        signed = next(item for item in original["gates"] if item["id"] == "signed-proof")
        self.assertEqual("FAIL", signed["status"])
        self.assertEqual("validator-fail-open", signed["reasonCode"])
        self.assertEqual(0, signed["exitCode"])

        forged = copy.deepcopy(original)
        signed = next(item for item in forged["gates"] if item["id"] == "signed-proof")
        signed["status"] = "PASS"
        signed["reasonCode"] = "process-passed"
        forged["acceptanceStatus"] = "PASS"
        write_json(output / "result.json", forged)
        with self.assertRaisesRegex(RUNNER.GateContractError, "external-attestation"):
            RUNNER.verify_receipt(
                self.repo,
                output / "result.json",
                expected_target="signed",
                evidence_root=self.evidence,
            )

    def test_mac_harmony_platform_reinspection_validator_can_pass_and_verify(self) -> None:
        value = mac_harmony_reinspection_manifest()
        source_sha = self.commit_manifest(value)
        self.descriptor(
            "signed-mac-harmony", source_sha, evidence_id="signed/mac-harmony.json"
        )
        output = self.next_output()
        code, _stdout, stderr = self.call(
            *self.formal_args(source_sha, "signed-mac-harmony", output)
        )
        self.assertEqual(0, code, stderr)
        receipt = RUNNER.verify_receipt(
            self.repo,
            output / "result.json",
            expected_target="signed-mac-harmony",
            evidence_root=self.evidence,
        )
        signed = next(
            item for item in receipt["gates"] if item["id"] == "signed-mac-harmony"
        )
        self.assertEqual("PASS", signed["status"])
        self.assertEqual("process-passed", signed["reasonCode"])
        self.assertEqual(0, signed["exitCode"])
        self.assertEqual("signed-release-mac-harmony-v3", signed["validatorId"])

    def test_mac_harmony_reinspection_validator_scope_mutations_are_rejected(self) -> None:
        mutations = {
            "gate-id": lambda value: value["gates"][2].update(id="signed-android"),
            "owner": lambda value: value["gates"][2].update(owner="fixture-owner"),
            "platform": lambda value: value["gates"][2].update(platform="macos+android"),
            "stage": lambda value: value["gates"][2].update(stage="local-mac-harmony"),
            "required": lambda value: value["gates"][2].update(required=False),
            "evidence-id": lambda value: value["gates"][2].update(
                evidenceId="signed/android.json"
            ),
            "evidence-class": lambda value: value["gates"][2].update(
                evidenceClass="STORE"
            ),
            "argv": lambda value: value["gates"][2]["validatorArgv"].__setitem__(
                -1, "macos,android"
            ),
            "requires": lambda value: value["gates"][2].update(requires={}),
            "timeout": lambda value: value["gates"][2].update(timeoutSeconds=1799),
            "stage-dependency": lambda value: value["stages"]["signed-mac-harmony"].update(
                dependsOn=["integration"]
            ),
        }
        for name, mutate in mutations.items():
            with self.subTest(name=name):
                value = mac_harmony_reinspection_manifest()
                mutate(value)
                raw = json.dumps(value, sort_keys=True).encode()
                with self.assertRaisesRegex(
                    RUNNER.GateContractError, "platform-reinspection-scope"
                ):
                    RUNNER.load_manifest_bytes(raw)

    def test_validator_digest_changes_with_tracked_implementation_blob(self) -> None:
        value = manifest(
            [
                command_gate("integration-pass", "integration"),
                evidence_gate("signed-proof", "signed", 75),
            ]
        )
        first_sha = self.commit_manifest(value)
        parsed, _digest, _raw = RUNNER.load_manifest(
            self.repo / RUNNER.CANONICAL_MANIFEST
        )
        gate = next(item for item in parsed["gates"] if item["id"] == "signed-proof")
        first_digest, first_binding = RUNNER.validator_digest(
            self.repo, gate, first_sha
        )
        (self.repo / "validator_fixture.py").write_text(
            "import sys\n# implementation changed\nraise SystemExit(int(sys.argv[1]))\n",
            encoding="utf-8",
        )
        subprocess.run(
            ["git", "-C", str(self.repo), "add", "validator_fixture.py"], check=True
        )
        subprocess.run(
            ["git", "-C", str(self.repo), "commit", "-q", "-m", "validator change"],
            check=True,
        )
        second_sha = RUNNER.git_output(self.repo, "rev-parse", "HEAD")
        second_digest, second_binding = RUNNER.validator_digest(
            self.repo, gate, second_sha
        )
        self.assertNotEqual(first_binding["validatorSourceSha256"], second_binding["validatorSourceSha256"])
        self.assertNotEqual(first_digest, second_digest)

    def test_validated_evidence_receipt_records_validator_artifact_and_signer_bindings(self) -> None:
        value = manifest(
            [command_gate("integration-pass", "integration"), evidence_gate("signed-proof", "signed")]
        )
        source_sha = self.commit_manifest(value)
        self.descriptor("signed-proof", source_sha)
        output = self.next_output()
        code, _stdout, _stderr = self.call(*self.formal_args(source_sha, "signed", output))
        self.assertEqual(0, code)
        result = RUNNER.verify_receipt(
            self.repo,
            output / "result.json",
            expected_target="signed",
            evidence_root=self.evidence,
        )
        signed = next(item for item in result["gates"] if item["id"] == "signed-proof")
        self.assertEqual("fixture-signed-validator", signed["validatorId"])
        self.assertRegex(signed["validatorDigest"], r"^[0-9a-f]{64}$")
        self.assertEqual("validator_fixture.py", signed["validatorSourcePath"])
        self.assertRegex(signed["validatorSourceSha256"], r"^[0-9a-f]{64}$")
        self.assertEqual("SELF_REPORTED", signed["validatorDependencyTrust"])
        self.assertEqual("SELF_REPORTED", signed["evidence"]["trust"])
        self.assertEqual(["1" * 64], signed["evidence"]["artifactSha256"])
        self.assertEqual(["2" * 64], signed["evidence"]["signerSha256"])
        forged = copy.deepcopy(result)
        forged_signed = next(
            item for item in forged["gates"] if item["id"] == "signed-proof"
        )
        forged_signed["evidence"]["trust"] = "ATTESTED"
        write_json(output / "result.json", forged)
        with self.assertRaisesRegex(RUNNER.GateContractError, "binding-mismatch"):
            RUNNER.verify_receipt(
                self.repo,
                output / "result.json",
                expected_target="signed",
                evidence_root=self.evidence,
            )
        write_json(output / "result.json", result)
        (self.evidence / "payload.bin").write_bytes(b"tampered")
        with self.assertRaisesRegex(RUNNER.GateContractError, "content"):
            RUNNER.verify_receipt(
                self.repo,
                output / "result.json",
                expected_target="signed",
                evidence_root=self.evidence,
            )

    def test_evidence_descriptor_binds_source_and_file_content(self) -> None:
        value = manifest(
            [command_gate("integration-pass", "integration"), evidence_gate("signed-proof", "signed")]
        )
        source_sha = self.commit_manifest(value)
        descriptor = self.descriptor("signed-proof", source_sha)
        parsed_manifest, _digest, _raw = RUNNER.load_manifest(self.repo / RUNNER.CANONICAL_MANIFEST)
        gate = next(item for item in parsed_manifest["gates"] if item["id"] == "signed-proof")
        RUNNER._load_evidence_descriptor(self.evidence, gate, source_sha)
        document = json.loads(descriptor.read_text())
        document["sourceSha"] = "b" * 40
        write_json(descriptor, document)
        with self.assertRaisesRegex(RUNNER.GateContractError, "source-sha"):
            RUNNER._load_evidence_descriptor(self.evidence, gate, source_sha)
        document["sourceSha"] = source_sha
        write_json(descriptor, document)
        (self.evidence / "payload.bin").write_bytes(b"changed")
        with self.assertRaisesRegex(RUNNER.GateContractError, "content"):
            RUNNER._load_evidence_descriptor(self.evidence, gate, source_sha)

    def test_result_schema_names_run_and_acceptance_status_separately(self) -> None:
        schema = json.loads(
            (ROOT / "qa/contracts/gate-result-v2.schema.json").read_text(encoding="utf-8")
        )
        required = set(schema["required"])
        self.assertTrue(
            {
                "runStatus", "acceptanceStatus", "authoritative", "scope",
                "runnerPath", "runnerSha256", "executionTrust", "executionIsolation",
            } <= required
        )
        gate_properties = schema["$defs"]["gate"]["properties"]
        self.assertTrue(
            {
                "executor", "validatorId", "validatorDigest", "validatorSourcePath",
                "validatorSourceSha256", "validatorDependencyTrust", "kind", "argv",
            }
            <= set(gate_properties)
        )
        self.assertEqual("SELF_REPORTED", schema["properties"]["executionTrust"]["const"])
        self.assertIn("TARGET_CLOSURE", schema["properties"]["scope"]["enum"])
        self.assertIn("allOf", schema["$defs"]["gate"])
        self.assertEqual(
            ["PASS", "FAIL", "NOT_EXECUTED", "BLOCKED"],
            schema["$defs"]["status"]["enum"],
        )



if __name__ == "__main__":
    unittest.main()  # noqa: F405
