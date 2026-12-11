"""Verifier doubles shared by Harmony private debug-builder tests."""

from __future__ import annotations

import hashlib
from pathlib import Path

from harmony_device_debug.contracts import DebugBuildError


class StaticProfileVerifier:
    def __init__(self, fail: bool = False) -> None:
        self.fail = fail
        self.calls: list[tuple[Path, str, str]] = []

    def verify(
        self,
        profile: Path,
        expected_bundle: str,
        expected_certificate_sha256: str,
    ) -> dict[str, object]:
        self.calls.append((profile, expected_bundle, expected_certificate_sha256))
        if self.fail:
            raise DebugBuildError("official-profile-verifier-failed")
        return {
            "bundleId": expected_bundle,
            "certificateSha256": expected_certificate_sha256,
            "profileType": "debug",
            "status": "OFFICIAL_VERIFY_PROFILE_PASS",
        }


class StaticArtifactVerifier:
    def __init__(
        self,
        *,
        fail: bool = False,
        mutation: tuple[str, object] | None = None,
        mutate_file: bool = False,
    ) -> None:
        self.fail = fail
        self.mutation = mutation
        self.mutate_file = mutate_file
        self.calls: list[tuple[Path, str]] = []

    def verify(self, hap: Path, expected_signer_sha256: str) -> dict[str, object]:
        self.calls.append((hap, expected_signer_sha256))
        if self.fail:
            raise DebugBuildError("official-hap-verifier-failed")
        before = hashlib.sha256(hap.read_bytes()).hexdigest()
        value: dict[str, object] = {
            "bundleId": "com.superconnect.pad",
            "version": "1.0.0",
            "build": "2",
            "versionCode": "1000004",
            "debug": True,
            "module": {
                "name": "entry",
                "type": "entry",
                "deviceTypes": ["phone", "tablet"],
                "deliveryWithInstall": True,
            },
            "capabilities": [
                "authenticated-records", "tcp-receiver", "udp-receiver",
                "tcp-source", "view-only-source",
            ],
            "roles": ["receiver", "sender"],
            "productMarkers": ["sc_harmony_standard_composition_v1"],
            "coreAbiComposition": "VERIFIED",
            "sha256": before,
            "signerSha256": expected_signer_sha256,
        }
        if self.mutation is not None:
            key, replacement = self.mutation
            if key.startswith("module."):
                module = value["module"]
                assert isinstance(module, dict)
                module[key.split(".", 1)[1]] = replacement
            else:
                value[key] = replacement
        if self.mutate_file:
            hap.write_bytes(hap.read_bytes() + b"changed-after-verification")
        return value


__all__ = ["StaticArtifactVerifier", "StaticProfileVerifier"]
