"""Build explicit host-only Direct v4 artifact/receipt/manifest fixtures."""

from __future__ import annotations

import base64
import hashlib
import json
from pathlib import Path
from typing import Any, Optional

from release_core_abi import expected_core_abis
from release_manifest_direct_v4 import bind_manifest
from release_manifest_direct_v4_contract import PLATFORM_RULES


SOURCE = {
    "gitSha": "1" * 40,
    "gitTree": "2" * 40,
    "dirty": False,
    "checkout": "clean",
}
VERSION = "2.0.0"
UPDATE_PUBLIC_KEY = bytes(range(32))
UPDATE_PUBLIC_KEY_BASE64 = base64.b64encode(UPDATE_PUBLIC_KEY).decode("ascii")
UPDATE_PUBLIC_KEY_SHA256 = hashlib.sha256(UPDATE_PUBLIC_KEY).hexdigest()


class DirectReleaseFixture:
    def __init__(self, root: Path) -> None:
        self.root = root
        self.release_set = root / "release-set"
        self.release_set.mkdir(parents=True, exist_ok=True)

    def _platform(self, platform: str, build: str) -> dict[str, Any]:
        rules = PLATFORM_RULES[platform]
        architectures = {
            "macos": ["arm64", "x86_64"],
            "windows": ["x64"],
            "android": ["arm64-v8a"],
        }[platform]
        return {
            "name": platform,
            "architectures": architectures,
            "nativeVersion": VERSION,
            "nativeBuild": build,
            "installedIdentity": {
                "kind": rules["identityKind"],
                "id": rules["identityId"],
                "version": VERSION,
                "build": build,
            },
            "updater": rules["updater"],
        }

    def _product(self, platform: str) -> dict[str, Any]:
        rules = PLATFORM_RULES[platform]
        return {
            "edition": "standard",
            "roles": sorted(rules["roles"]),
            "capabilities": sorted(rules["capabilities"]),
            "productMarkers": [rules["marker"]],
        }

    def _compatibility(self, platform_value: dict[str, Any]) -> dict[str, Any]:
        rules = PLATFORM_RULES[platform_value["name"]]
        targets = sorted(
            rules["targets"][architecture]
            for architecture in platform_value["architectures"]
        )
        identities = expected_core_abis(platform_value["name"])
        return {
            "companionCompatibilityId": "sc-core1-frame1-auth1-record1-cap1",
            "coreAbi": 1,
            "secureConnection": "SC-SECURE-CONNECTION-v1",
            "protocol": {
                "frame": 1,
                "auth": "SC-AUTH-v1",
                "record": "SC-RECORD-v1",
                "capability": 1,
            },
            "coreAbis": [
                {"target": target, "variant": "full", "identity": identities[target]}
                for target in targets
            ],
        }

    @staticmethod
    def _canonical(value: Any) -> bytes:
        return (
            json.dumps(value, ensure_ascii=False, sort_keys=True, separators=(",", ":"))
            + "\n"
        ).encode()

    def inputs(
        self,
        platform: str,
        build: str,
        *,
        predecessor: Optional[dict[str, str]] = None,
        evidence: str = "fixture",
        artifact_bytes: Optional[bytes] = None,
        channel: str = "stable",
    ) -> tuple[Path, Path, Path, Path]:
        rules = PLATFORM_RULES[platform]
        source_artifact = self.root / (
            "source-superconnect-%s-%s.%s" % (platform, build, rules["extension"])
        )
        raw = artifact_bytes or (
            self._canonical({"platform": platform, "build": build})
            if evidence == "native"
            else ("fixture-%s-%s\n" % (platform, build)).encode()
        )
        source_artifact.write_bytes(raw)
        artifact_digest = hashlib.sha256(raw).hexdigest()
        artifact_size = len(raw)
        artifact_relative = (
            "artifacts/%s/superconnect-standard-%s.%s"
            % (platform, artifact_digest, rules["extension"])
        )
        platform_value = self._platform(platform, build)
        product = self._product(platform)
        compatibility = self._compatibility(platform_value)
        payload_raw = raw if platform == "android" else ("payload-%s-%s" % (platform, build)).encode()
        package_binding = {
            "relation": rules["relation"],
            "payload": {
                "member": rules["payloadMember"],
                "kind": rules["payloadKind"],
                "sha256": hashlib.sha256(payload_raw).hexdigest(),
                "sizeBytes": len(payload_raw),
            },
        }
        update_signature = None
        if evidence == "native" and platform in {"macos", "windows"}:
            update_signature = {
                "format": "ed25519",
                "publicKeyBase64": UPDATE_PUBLIC_KEY_BASE64,
                "publicKeySha256": UPDATE_PUBLIC_KEY_SHA256,
                "value": base64.b64encode(bytes(range(64))).decode("ascii"),
            }
        signing = {
            "scheme": rules["scheme"],
            "signerSha256": "4" * 64,
            "updateSignature": update_signature,
        }
        receipt = {
            "contract": {
                "name": "superconnect.direct-artifact-inspection",
                "version": 1,
            },
            "evidenceClass": evidence,
            "source": SOURCE,
            "platform": platform_value,
            "product": product,
            "compatibility": compatibility,
            "artifact": {
                "file": artifact_relative,
                "kind": "file",
                "format": rules["format"],
                "sha256": artifact_digest,
                "sizeBytes": artifact_size,
            },
            "packageBinding": package_binding,
            "signing": signing,
            "inspector": {
                "id": (
                    rules["inspector"]
                    if evidence == "native"
                    else rules["fixtureInspector"]
                ),
                "version": "1",
                "implementationSha256": "5" * 64,
            },
        }
        receipt_path = self.root / (
            "inspection-%s-%s-%s.json" % (platform, channel, build)
        )
        receipt_path.write_bytes(
            (
                json.dumps(receipt, ensure_ascii=False, sort_keys=True, separators=(",", ":"))
                + "\n"
            ).encode()
        )
        draft = {
            "evidenceClass": evidence,
            "source": SOURCE,
            "release": {
                "id": "%s-%s-%s" % (platform, channel, build.replace(".", "-")),
                "version": VERSION,
                "build": build,
                "channel": channel,
                "createdAtUtc": "2026-09-13T00:00:00Z",
            },
            "product": product,
            "compatibility": compatibility,
            "platform": platform_value,
            "artifact": {
                "name": rules["artifactName"],
                "format": rules["format"],
                "packageBinding": package_binding,
                "signing": signing,
            },
            "feed": {
                "url": (
                    "https://superconnect.geminihe.org/updates/%s/%s/%s"
                    % (
                        platform,
                        channel,
                        "update.json" if platform == "android" else "appcast.xml",
                    )
                ),
                "predecessor": predecessor,
            },
        }
        draft_path = self.release_set / (
            "draft-%s-%s-%s.json" % (platform, channel, build)
        )
        draft_path.write_text(
            json.dumps(draft, ensure_ascii=False, indent=2, sort_keys=True) + "\n",
            encoding="utf-8",
        )
        output = self.release_set / (
            "manifest-%s-%s-%s.json" % (platform, channel, build)
        )
        return draft_path, source_artifact, receipt_path, output

    def bind(
        self,
        platform: str,
        build: str,
        *,
        predecessor: Optional[dict[str, str]] = None,
        artifact_bytes: Optional[bytes] = None,
        channel: str = "stable",
    ) -> Path:
        draft, artifact, receipt, output = self.inputs(
            platform,
            build,
            predecessor=predecessor,
            artifact_bytes=artifact_bytes,
            channel=channel,
        )
        bind_manifest(
            draft,
            artifact,
            receipt,
            output,
            fixture=True,
            _source_fact=SOURCE,
        )
        return output
