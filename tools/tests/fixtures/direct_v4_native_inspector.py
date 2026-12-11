#!/usr/bin/python3
"""Host-only inspector for the private Direct v4 request snapshots."""

from __future__ import annotations

import base64
import hashlib
import json
import os
import sys
from pathlib import Path


REQUEST = {
    "name": "superconnect.direct-native-inspection-request",
    "version": 3,
}
RESPONSE = {
    "name": "superconnect.direct-native-inspection-verification",
    "version": 3,
}
RUNTIME_ORIGIN = "https://commercial.geminihe.org"
RUNTIME_KEY_ID = "commercial-superconnect-production-1"
RUNTIME_PUBLIC_KEY = (
    "BMDUeXxJRgRWAnLKAh348RX-HjozXhc4mALIspf0IkbUMdhGdaK__N4FoxJTekGivL2Ga1ssC4mSZf9FnnwN_WI"
)
RUNTIME_KEY_VERIFY_FROM = 1
RUNTIME_KEY_VERIFY_UNTIL = 4102444800
KINDS = {
    "macos": "macos-commercial-direct-files",
    "windows": "windows-commercial-runtime-files",
    "android": "android-commercial-direct-inputs",
}
BINDINGS = {
    "macos": {
        "licenseConfig": {
            "kind": "bundle-resource",
            "path": "Superconnect.app/Contents/Resources/commercial-license-config.json",
            "comparison": "exact-bytes",
        },
        "runtimeConfig": {
            "kind": "bundle-resource",
            "path": "Superconnect.app/Contents/Resources/commercial-runtime-config.json",
            "comparison": "exact-bytes",
        }
    },
    "windows": {
        "config": {
            "kind": "executable-adjacent-file",
            "anchor": "superconnect.exe",
            "path": "commercial-runtime-config.json",
            "comparison": "exact-bytes",
        },
        "trust": {
            "kind": "executable-adjacent-file",
            "anchor": "superconnect.exe",
            "path": "commercial-runtime-trust-config.json",
            "comparison": "exact-bytes",
        },
    },
    "android": {
        "runtimeConfig": {
            "kind": "android-asset",
            "path": "assets/commercial-runtime-config.json",
            "comparison": "exact-bytes",
        },
        "resources": {
            "kind": "android-compiled-resources",
            "package": "com.superconnect.receiver",
            "names": [
                "sc_commercial_runtime_service_origin",
                "sc_commercial_runtime_license_issuer",
                "sc_commercial_runtime_license_key_id",
                "sc_commercial_runtime_license_public_key",
            ],
            "comparison": "decoded-values",
        }
    },
}


def canonical(value: object) -> bytes:
    return (
        json.dumps(value, ensure_ascii=False, sort_keys=True, separators=(",", ":"))
        + "\n"
    ).encode()


def sha256(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as source:
        for chunk in iter(lambda: source.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def decoded_key_hash(encoded: str) -> str:
    raw = base64.urlsafe_b64decode(encoded + "=" * ((4 - len(encoded) % 4) % 4))
    if len(raw) != 65 or raw[0] != 4:
        raise ValueError("invalid P-256 key")
    return hashlib.sha256(raw).hexdigest()


def license_v2_trust(audience: str) -> dict[str, object]:
    return {
        "tokenType": "SC-LICENSE-v2",
        "issuer": RUNTIME_ORIGIN,
        "audience": audience,
        "policyRevision": 2,
        "verificationKeys": [{
            "keyId": RUNTIME_KEY_ID,
            "publicKeySec1Base64Url": RUNTIME_PUBLIC_KEY,
            "verifyFrom": RUNTIME_KEY_VERIFY_FROM,
            "verifyUntil": RUNTIME_KEY_VERIFY_UNTIL,
        }],
    }


def expected_runtime(platform: str) -> dict[str, object]:
    if platform == "macos":
        return {
            "licenseConfig": {
                "contract": "superconnect.mac-commercial-license-config.v1",
                "environment": "PRODUCTION",
                "issuer": RUNTIME_ORIGIN,
                "audience": "com.superconnect.mac",
                "refreshUrl": RUNTIME_ORIGIN + "/v1/tenants/superconnect/grants/refresh",
                "checkoutUrl": RUNTIME_ORIGIN + "/v1/checkout/paddle",
                "verificationKeys": [{
                    "kid": RUNTIME_KEY_ID,
                    "publicKeySEC1Base64URL": RUNTIME_PUBLIC_KEY,
                }],
            },
            "runtimeConfig": {
                "contract": "COMMERCIAL-SDK-C-v1",
                "serviceOrigin": RUNTIME_ORIGIN,
                "applicationId": "superconnect",
                "clientTargetId": "superconnect.macos.direct",
                "environment": "production",
                "sdk": {
                    "name": "commercial-sdk-c",
                    "version": "1.3.0",
                    "platform": "macos",
                },
                "trustedHostedFlowOrigins": [RUNTIME_ORIGIN],
                "licenseV2Trust": license_v2_trust("com.superconnect.mac"),
            },
        }
    if platform == "windows":
        return {
            "config": {
                "contract": "COMMERCIAL-SDK-C-v1",
                "serviceOrigin": RUNTIME_ORIGIN,
                "applicationId": "superconnect",
                "clientTargetId": "superconnect.windows.direct",
                "environment": "production",
                "sdk": {
                    "name": "commercial-sdk-c",
                    "version": "1.1.0",
                    "platform": "windows",
                },
                "trustedHostedFlowOrigins": [RUNTIME_ORIGIN],
            },
            "trust": {
                "contract": "superconnect.windows-commercial-runtime-trust.v1",
                "environment": "production",
                "issuer": RUNTIME_ORIGIN,
                "keyId": RUNTIME_KEY_ID,
                "audience": "com.superconnect.windows",
                "verificationKeySEC1Base64URL": RUNTIME_PUBLIC_KEY,
            },
        }
    return {
        "runtimeConfig": {
            "contract": "COMMERCIAL-SDK-C-v1",
            "serviceOrigin": RUNTIME_ORIGIN,
            "applicationId": "superconnect",
            "clientTargetId": "superconnect.android.direct",
            "environment": "production",
            "sdk": {
                "name": "commercial-sdk-c",
                "version": "1.3.0",
                "platform": "android",
            },
            "trustedHostedFlowOrigins": [RUNTIME_ORIGIN],
            "licenseV2Trust": license_v2_trust("com.superconnect.receiver"),
        },
        "resources": {
            "environment": "production",
            "purchaseChannel": "approved-direct-apk",
            "resources": {
                "sc_commercial_runtime_service_origin": RUNTIME_ORIGIN,
                "sc_commercial_runtime_license_issuer": RUNTIME_ORIGIN,
                "sc_commercial_runtime_license_key_id": RUNTIME_KEY_ID,
                "sc_commercial_runtime_license_public_key": RUNTIME_PUBLIC_KEY,
            },
        }
    }


def trust_identities(platform: str, name: str) -> list[dict[str, str]]:
    if platform == "macos" and name == "licenseConfig":
        return [{
            "keyId": RUNTIME_KEY_ID,
            "publicKeySha256": decoded_key_hash(RUNTIME_PUBLIC_KEY),
        }]
    if (platform, name) in {
        ("macos", "runtimeConfig"),
        ("windows", "trust"),
        ("android", "runtimeConfig"),
        ("android", "resources"),
    }:
        return [{
            "keyId": RUNTIME_KEY_ID,
            "publicKeySha256": decoded_key_hash(RUNTIME_PUBLIC_KEY),
        }]
    return []


def fail() -> int:
    return 2


def main() -> int:
    if len(sys.argv) != 4 or sys.argv[1:3] != ["verify-direct-v1", "--request"]:
        return fail()
    request_path = Path(sys.argv[3])
    executed = Path(sys.argv[0])
    if (
        not request_path.is_absolute()
        or Path.cwd() != request_path.parent
        or executed.name != "native-inspector"
        or executed.parent.parent != request_path.parent
    ):
        return fail()
    try:
        raw = request_path.read_bytes()
        request = json.loads(raw.decode("utf-8"))
    except (OSError, UnicodeError, json.JSONDecodeError):
        return fail()
    if request.get("contract") != REQUEST or raw != canonical(request):
        return fail()
    release_root = Path(request["releaseRoot"]["path"])
    if (
        not release_root.is_absolute()
        or release_root.parent != request_path.parent
        or release_root.name != "release"
    ):
        return fail()
    platform = request["platform"]["name"]
    runtime = request["runtime"]
    if runtime.get("kind") != KINDS.get(platform):
        return fail()
    expected = expected_runtime(platform)
    inputs = {
        "artifact": request["artifact"],
        "receipt": request["inspectionReceipt"],
        **runtime["inputs"],
    }
    try:
        for item in inputs.values():
            path = Path(item["path"])
            if not path.is_absolute() or not path.is_relative_to(release_root):
                return fail()
            if sha256(path) != item["sha256"] or path.stat().st_size != item["sizeBytes"]:
                return fail()
        receipt = json.loads(Path(inputs["receipt"]["path"]).read_text(encoding="utf-8"))
        artifact = json.loads(Path(inputs["artifact"]["path"]).read_text(encoding="utf-8"))
        for name, value in expected.items():
            item = runtime["inputs"][name]
            resolved = json.loads(Path(item["path"]).read_text(encoding="utf-8"))
            if (
                resolved != value
                or item["resolved"] != value
                or item["artifactBinding"] != BINDINGS[platform][name]
                or item["trustIdentities"] != trust_identities(platform, name)
            ):
                return fail()
    except (KeyError, OSError, UnicodeError, ValueError, json.JSONDecodeError):
        return fail()
    marker = {
        "platform": platform,
        "runtime": {
            name: {
                "sha256": runtime["inputs"][name]["sha256"],
                "artifactBinding": BINDINGS[platform][name],
            }
            for name in expected
        },
    }
    if artifact != marker:
        return fail()
    signature = request["artifact"]["signing"]["updateSignature"]
    if signature is not None:
        try:
            key = base64.b64decode(signature["publicKeyBase64"], validate=True)
        except (KeyError, ValueError):
            return fail()
        if len(key) != 32 or hashlib.sha256(key).hexdigest() != signature["publicKeySha256"]:
            return fail()
    root_identity = request["releaseRoot"]["identity"]
    root_identity_sha = hashlib.sha256(canonical(root_identity)).hexdigest()
    receipt_runtime = {
        "kind": runtime["kind"],
        **{
            name: {
                key: runtime["inputs"][name][key]
                for key in ("file", "kind", "sha256", "sizeBytes", "selection")
            }
            for name in expected
        },
    }
    root_runtime = {
        "kind": runtime["kind"],
        "inputs": {
            name: {
                "relativePath": runtime["inputs"][name]["file"],
                "sha256": runtime["inputs"][name]["sha256"],
                "sizeBytes": runtime["inputs"][name]["sizeBytes"],
                "artifactBinding": BINDINGS[platform][name],
                "trustIdentities": trust_identities(platform, name),
            }
            for name in expected
        },
    }
    if (
        root_identity_sha != request["releaseRoot"]["identitySha256"]
        or "sourcePath" in root_identity
        or root_identity["platform"] != {
            key: request["platform"][key]
            for key in ("name", "architectures", "installedIdentity")
        }
        or root_identity["source"].get("dirty") is not False
        or root_identity["source"].get("checkout") != "clean"
        or root_identity["artifactRelativePath"] != receipt["artifact"]["file"]
        or root_identity["receiptContract"] != receipt["contract"]
        or receipt["runtime"] != receipt_runtime
        or root_identity["runtime"] != root_runtime
    ):
        return fail()
    runtime_response = {
        "kind": runtime["kind"],
        "inputs": {
            name: {
                "sha256": runtime["inputs"][name]["sha256"],
                "sizeBytes": runtime["inputs"][name]["sizeBytes"],
                "artifactBinding": BINDINGS[platform][name],
                "trustIdentities": trust_identities(platform, name),
            }
            for name in expected
        },
    }
    response = {
        "contract": RESPONSE,
        "requestSha256": hashlib.sha256(raw).hexdigest(),
        "releaseRootIdentitySha256": root_identity_sha,
        "platform": platform,
        "artifactSha256": inputs["artifact"]["sha256"],
        "receiptSha256": inputs["receipt"]["sha256"],
        "runtime": runtime_response,
        "inspectorImplementationSha256": sha256(Path(sys.argv[0])),
    }
    os.write(sys.stdout.fileno(), canonical(response))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
