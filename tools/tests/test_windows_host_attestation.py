#!/usr/bin/env python3

import hashlib
import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tools/gates"))
import windows_host_attestation as subject  # noqa: E402


class WindowsHostAttestationTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory(prefix="sc-windows-host-")
        self.root = Path(self.temporary.name)
        subprocess.run(["ssh-keygen", "-q", "-t", "ed25519", "-N", "", "-f", str(self.root / "key")], check=True)
        key = (self.root / "key.pub").read_text().split()[:2]
        self.public_key = " ".join(key)
        self.host_id = "owned-windows-runner"
        self.value = {
            "contract": subject.CONTRACT, "hostId": self.host_id,
            "publicKeySha256": hashlib.sha256(self.public_key.encode()).hexdigest(),
            "sourceSha": "1" * 40, "releaseManifestSha256": "2" * 64,
            "artifactSha256": "3" * 64, "signerSha256": "4" * 64,
            "inspectionReceiptSha256": "5" * 64,
            "inspector": {"contract": {"name": "superconnect.inspector-source-bundle", "version": 1},
                          "inspectorId": "official-windows-release-reinspection-v1",
                          "platform": "windows", "sources": [],
                          "tools": [{"id": name, "path": "C:/" + name, "sha256": "7" * 64, "size": 1}
                                    for name in sorted(subject.WINDOWS_TOOL_IDS)]},
            "status": "PASS",
        }
        self.value["inspectorDigest"] = hashlib.sha256(
            json.dumps(self.value["inspector"], ensure_ascii=False, sort_keys=True, separators=(",", ":")).encode()
        ).hexdigest()
        self.attestation = self.root / "attestation.json"
        self.signature = self.root / "attestation.sig"
        self.trust = self.root / "trust.json"
        self.attestation.write_bytes(subject.canonical(self.value))
        self.trust.write_bytes(subject.canonical({
            "contract": subject.TRUST_CONTRACT,
            "hosts": [{"id": self.host_id, "algorithm": "ssh-ed25519",
                       "publicKey": self.public_key,
                       "publicKeySha256": self.value["publicKeySha256"], "status": "active"}],
        }))
        subprocess.run(["ssh-keygen", "-Y", "sign", "-f", str(self.root / "key"),
                        "-n", subject.NAMESPACE, str(self.attestation)], check=True,
                       stdout=subprocess.DEVNULL)
        Path(str(self.attestation) + ".sig").replace(self.signature)

    def tearDown(self): self.temporary.cleanup()

    def validate(self, **changes):
        args = dict(source_sha="1" * 40, release_manifest_sha256="2" * 64,
                    artifact_sha256="3" * 64, signer_sha256="4" * 64,
                    inspection_receipt_sha256="5" * 64,
                    inspector_digest=self.value["inspectorDigest"], expected_sources=[])
        args.update(changes)
        return subject.validate(self.attestation, self.signature, self.trust, **args)

    def test_valid_signed_host_attestation(self):
        self.assertEqual(self.host_id, self.validate()["hostId"])

    def test_every_release_binding_is_enforced(self):
        for field in ("source_sha", "release_manifest_sha256", "artifact_sha256",
                      "signer_sha256", "inspection_receipt_sha256", "inspector_digest"):
            with self.subTest(field=field), self.assertRaises(subject.GateContractError):
                self.validate(**{field: "f" * (40 if field == "source_sha" else 64)})

    def test_unenrolled_or_mutated_signature_fails(self):
        self.trust.write_bytes(subject.canonical({"contract": subject.TRUST_CONTRACT, "hosts": []}))
        with self.assertRaises(subject.WindowsHostUnavailable): self.validate()
        self.trust.write_bytes(subject.canonical({
            "contract": subject.TRUST_CONTRACT,
            "hosts": [{"id": self.host_id, "algorithm": "ssh-ed25519",
                       "publicKey": self.public_key,
                       "publicKeySha256": self.value["publicKeySha256"], "status": "active"}],
        }))
        signature = bytearray(self.signature.read_bytes())
        signature[len(signature) // 2] ^= 1
        self.signature.write_bytes(signature)
        with self.assertRaises(subject.GateContractError): self.validate()

    def test_native_receipt_must_match_manifest_identity(self):
        native = {"artifact": {"packageName": "com.superconnect.windows", "version": "1.0.0", "build": "1"},
                  "core": {"target": "x86_64-pc-windows-msvc", "variant": "full", "abiIdentity": "a" * 16}}
        artifact = {"bundleId": "com.superconnect.windows", "version": "1.0.0", "build": "1",
                    "roles": subject.WINDOWS_ROLES, "capabilities": subject.WINDOWS_CAPABILITIES,
                    "productMarkers": subject.WINDOWS_MARKERS,
                    "coreAbis": [{"target": "x86_64-pc-windows-msvc", "variant": "full", "identity": "a" * 16}]}
        subject.require_native_manifest_binding(native, artifact)
        for field in ("bundleId", "version", "build", "roles", "capabilities", "productMarkers", "coreAbis"):
            changed = dict(artifact)
            changed[field] = [] if isinstance(artifact[field], list) else "wrong"
            with self.subTest(field=field), self.assertRaises(subject.GateContractError):
                subject.require_native_manifest_binding(native, changed)

    def test_tool_set_is_exact(self):
        self.value["inspector"]["tools"] = self.value["inspector"]["tools"][:-1]
        self.value["inspectorDigest"] = hashlib.sha256(
            json.dumps(self.value["inspector"], ensure_ascii=False, sort_keys=True, separators=(",", ":")).encode()
        ).hexdigest()
        self.attestation.write_bytes(subject.canonical(self.value))
        subprocess.run(["ssh-keygen", "-Y", "sign", "-f", str(self.root / "key"),
                        "-n", subject.NAMESPACE, str(self.attestation)], check=True,
                       stdout=subprocess.DEVNULL)
        Path(str(self.attestation) + ".sig").replace(self.signature)
        with self.assertRaises(subject.GateContractError): self.validate(inspector_digest=self.value["inspectorDigest"])

    def test_verifier_does_not_use_path_ssh_keygen(self):
        fake = self.root / "ssh-keygen"
        fake.write_text("#!/bin/sh\nexit 0\n")
        fake.chmod(0o755)
        with mock.patch.dict("os.environ", {"PATH": str(self.root)}):
            self.assertEqual(self.host_id, self.validate()["hostId"])


if __name__ == "__main__": unittest.main()
