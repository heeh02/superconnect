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
from release_manifest_direct_v4_runtime import (
    ARTIFACT_BINDINGS,
    INPUT_NAMES,
    INPUT_STEMS,
    RUNTIME_KEY_ID,
    RUNTIME_KINDS,
    RUNTIME_ORIGIN,
    RUNTIME_PUBLIC_KEY,
    direct_operator_config,
)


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


def _digest(path: Path) -> tuple[str, int]:
    raw = path.read_bytes()
    return hashlib.sha256(raw).hexdigest(), len(raw)


class DirectReleaseFixture:
    def __init__(self, root: Path) -> None:
        self.root = root
        self.release_set = root / "release-set"
        self.release_set.mkdir(parents=True, exist_ok=True)
        self.config = self.release_set / "runtime-not-created"
        self.trust = self.release_set / "runtime-trust-not-created"
        self.runtime_paths: dict[str, Path] = {}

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

    def _runtime(self, platform: str, environment: str) -> dict[str, Any]:
        production = environment == "production"
        if platform == "macos":
            origin = RUNTIME_ORIGIN if production else "https://root.invalid"
            values = {
                "licenseConfig": {
                    "contract": "superconnect.mac-commercial-license-config.v1",
                    "environment": "PRODUCTION" if production else "ROOT",
                    "issuer": origin,
                    "audience": "com.superconnect.mac",
                    "refreshUrl": origin + "/v1/tenants/superconnect/grants/refresh",
                    "checkoutUrl": origin + "/v1/checkout/paddle",
                    "verificationKeys": [{
                        "kid": RUNTIME_KEY_ID,
                        "publicKeySEC1Base64URL": RUNTIME_PUBLIC_KEY,
                    }],
                },
                "runtimeConfig": direct_operator_config("macos") if production else {
                    "contract": "COMMERCIAL-SDK-C-v1",
                    "serviceOrigin": origin,
                    "applicationId": "superconnect",
                    "clientTargetId": "superconnect.macos.root",
                    "environment": environment,
                    "sdk": {
                        "name": "commercial-sdk-c",
                        "version": "1.1.0",
                        "platform": "macos",
                    },
                    "trustedHostedFlowOrigins": [origin],
                },
            }
            raw_values = {
                name: self._canonical(value) for name, value in values.items()
            }
        elif platform == "windows":
            origin = RUNTIME_ORIGIN if production else "https://root.invalid"
            values = {
                "config": direct_operator_config("windows") if production else {
                    "contract": "COMMERCIAL-SDK-C-v1",
                    "serviceOrigin": origin,
                    "applicationId": "superconnect",
                    "clientTargetId": "superconnect.windows.root",
                    "environment": environment,
                    "sdk": {"name": "commercial-sdk-c", "version": "1.1.0", "platform": "windows"},
                    "trustedHostedFlowOrigins": [origin],
                },
                "trust": {
                    "contract": "superconnect.windows-commercial-runtime-trust.v1",
                    "environment": environment,
                    "issuer": origin,
                    "keyId": RUNTIME_KEY_ID,
                    "audience": "com.superconnect.windows",
                    "verificationKeySEC1Base64URL": RUNTIME_PUBLIC_KEY,
                },
            }
            raw_values = {name: self._canonical(value) for name, value in values.items()}
        else:
            origin = RUNTIME_ORIGIN if production else "https://root.invalid"
            resources = {
                "environment": environment,
                "purchaseChannel": "approved-direct-apk",
                "resources": {
                    "sc_commercial_runtime_service_origin": origin,
                    "sc_commercial_runtime_license_issuer": origin,
                    "sc_commercial_runtime_license_key_id": RUNTIME_KEY_ID,
                    "sc_commercial_runtime_license_public_key": RUNTIME_PUBLIC_KEY,
                },
            }
            runtime_config = direct_operator_config("android") if production else {
                "contract": "COMMERCIAL-SDK-C-v1",
                "serviceOrigin": origin,
                "applicationId": "superconnect",
                "clientTargetId": "superconnect.android.root",
                "environment": environment,
                "sdk": {
                    "name": "commercial-sdk-c",
                    "version": "1.1.0",
                    "platform": "android",
                },
                "trustedHostedFlowOrigins": [origin],
            }
            values = {"runtimeConfig": runtime_config, "resources": resources}
            raw_values = {
                name: self._canonical(value) for name, value in values.items()
            }
        runtime: dict[str, Any] = {"kind": RUNTIME_KINDS[platform]}
        self.runtime_paths = {}
        for name in INPUT_NAMES[platform]:
            raw = raw_values[name]
            digest = hashlib.sha256(raw).hexdigest()
            path = self.release_set / (
                "runtime/%s/%s-%s.json" % (
                    platform, INPUT_STEMS[platform][name], digest
                )
            )
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(raw)
            self.runtime_paths[name] = path
            runtime[name] = {
                "file": path.relative_to(self.release_set).as_posix(),
                "kind": "file",
                "sha256": digest,
                "sizeBytes": len(raw),
                "selection": "standard-public",
            }
        self.config = self.runtime_paths[INPUT_NAMES[platform][0]]
        self.trust = self.runtime_paths.get("trust", self.config)
        return runtime

    @staticmethod
    def _canonical(value: Any) -> bytes:
        return (
            json.dumps(value, ensure_ascii=False, sort_keys=True, separators=(",", ":"))
            + "\n"
        ).encode()

    @staticmethod
    def _native_artifact(platform: str, runtime: dict[str, Any]) -> bytes:
        marker = {
            "platform": platform,
            "runtime": {
                name: {
                    "sha256": runtime[name]["sha256"],
                    "artifactBinding": ARTIFACT_BINDINGS[platform][name],
                }
                for name in INPUT_NAMES[platform]
            },
        }
        return DirectReleaseFixture._canonical(marker)

    def replace_runtime_input(
        self,
        draft: Path,
        receipt: Path,
        platform: str,
        name: str,
        mutate,
    ) -> Path:
        value = json.loads(self.runtime_paths[name].read_text(encoding="utf-8"))
        mutate(value)
        raw = self._canonical(value)
        digest = hashlib.sha256(raw).hexdigest()
        replacement = self.release_set / (
            "runtime/%s/%s-%s.json"
            % (platform, INPUT_STEMS[platform][name], digest)
        )
        replacement.write_bytes(raw)
        descriptor = {
            "file": replacement.relative_to(self.release_set).as_posix(),
            "kind": "file",
            "sha256": digest,
            "sizeBytes": len(raw),
            "selection": "standard-public",
        }
        for path in (draft, receipt):
            document = json.loads(path.read_text(encoding="utf-8"))
            document["runtime"][name] = descriptor
            path.write_bytes(
                self._canonical(document)
                if path == receipt
                else (json.dumps(document, indent=2, sort_keys=True) + "\n").encode()
            )
        self.runtime_paths[name] = replacement
        self.config = self.runtime_paths[INPUT_NAMES[platform][0]]
        self.trust = self.runtime_paths.get("trust", self.config)
        return replacement

    def inputs(
        self,
        platform: str,
        build: str,
        *,
        predecessor: Optional[dict[str, str]] = None,
        evidence: str = "fixture",
        artifact_bytes: Optional[bytes] = None,
        channel: str = "stable",
        runtime_environment: str = "production",
    ) -> tuple[Path, Path, Path, Path]:
        rules = PLATFORM_RULES[platform]
        source_artifact = self.root / (
            "source-superconnect-%s-%s.%s" % (platform, build, rules["extension"])
        )
        runtime = self._runtime(platform, runtime_environment)
        raw = artifact_bytes or (
            self._native_artifact(platform, runtime)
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
            "runtime": runtime,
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
            "runtime": runtime,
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
        runtime_environment: str = "production",
    ) -> Path:
        draft, artifact, receipt, output = self.inputs(
            platform,
            build,
            predecessor=predecessor,
            artifact_bytes=artifact_bytes,
            channel=channel,
            runtime_environment=runtime_environment,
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
