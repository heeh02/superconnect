"""Validate the frozen G2 C1-L2 SDK 1.3 configuration successor."""

from __future__ import annotations

import base64
import re

CONFIG_CONTRACT = "superconnect.commercial-runtime-sdk-config-successor.v2"
DESIGN_REF = "735d407806862aab87e9ed5617e8ce85ac477561"
PRODUCER_COMMIT = "86b7705f12707df4830b08c85f523069268a0bd6"
PRODUCER_TREE = "46b49b95f438c05391f311ce3d0abe04fec88355"
AUTHORITY_COMMIT = "b341ccfd4c0dd2d986936542d0ece0b3da398bd2"
AUTHORITY_TREE = "e741ff5629bab50dafe1078f50478a07298bc74c"
PRODUCER_CONTRACT_PATH = "contracts/superconnect-direction-entitlement-v2.json"
PRODUCER_CONTRACT_SHA256 = "287c7979d7fe5d7e96fe131a27bd4525388c794c19f004b100e175f6a5bf3efe"
PACKAGE_EVIDENCE_PATH = "evidence/superconnect-direction-sdk-v2-package-20260914.json"
PACKAGE_EVIDENCE_SHA256 = "4fa0c018f99be2d38bbb88d602db170ca9085602c8a368369f3230868792371f"
INSPECTION_RECEIPT_SHA256 = "d24da76e881843d75b3b7af0584d74a2108161243c0bf9b5aa917744f7028e5e"
STATUS = "SOURCE_ADOPTION_ONLY_NOT_RELEASE_CONFIGURATION"
KEY_WINDOW_STATUS = "INSPECTION_ONLY_NOT_APPROVED_ROTATION_SCHEDULE"
KEY_WINDOW = (1, 4102444800)
DIRECT = {
    "macos": ("apple-universal", "superconnect.macos.direct", "com.superconnect.mac"),
    "android": ("android-arm64", "superconnect.android.direct", "com.superconnect.receiver"),
}
ENVIRONMENTS = {
    "production": (
        "https://commercial.geminihe.org",
        "commercial-superconnect-production-1",
        "BMDUeXxJRgRWAnLKAh348RX-HjozXhc4mALIspf0IkbUMdhGdaK__N4FoxJTekGivL2Ga1ssC4mSZf9FnnwN_WI",
    ),
    "sandbox": (
        "https://sandbox-commercial.geminihe.org",
        "commercial-superconnect-sandbox-1",
        "BM2dLkAoqgnUZ_4d0W2sNvQCZR3UlihzhGpUr6v_H7BbkKT0_A4jyoONegsgkindEfTyAHZ_gWFL_r2I-MsL2Mk",
    ),
}
DEFERRED = [
    {"platform": "windows", "packageId": None,
     "reason": "CURRENT_RELEASE_SLICE_DEFERRED;NO_SDK_1_3_PACKAGE"},
    {"platform": "harmonyos", "packageId": None,
     "reason": "STORE_PAYMENT_DEFERRED;NO_SDK_1_3_PACKAGE"},
    {"platform": "ipados", "packageId": None,
     "reason": "CLIENT_DEVELOPMENT_DEFERRED;NO_SDK_1_3_PACKAGE"},
    {"platform": "linux", "packageId": None,
     "reason": "CLIENT_DEVELOPMENT_DEFERRED;HOST_TESTS_ONLY;NO_CLIENT_PACKAGE"},
]


def exact_object(value: object, keys: set[str], label: str) -> dict:
    if not isinstance(value, dict) or set(value) != keys:
        raise ValueError(f"{label}-keys")
    return value


def decode_public_key(value: object, label: str) -> None:
    try:
        if not isinstance(value, str) or "=" in value:
            raise ValueError(label)
        decoded = base64.urlsafe_b64decode(value + "==")
    except (TypeError, ValueError) as error:
        raise ValueError(label) from error
    if len(decoded) != 65 or decoded[0] != 4:
        raise ValueError(label)


def validate_operator(value: object, pin: dict, platform: str, target: str,
                      audience: str, environment: str) -> dict:
    keys = {
        "contract", "serviceOrigin", "applicationId", "clientTargetId",
        "environment", "sdk", "trustedHostedFlowOrigins", "licenseV2Trust",
    }
    value = exact_object(value, keys, f"config-{platform}-{environment}")
    exact_object(value["sdk"], {"name", "version", "platform"},
                 f"config-{platform}-{environment}-sdk")
    exact_object(
        value["licenseV2Trust"],
        {"tokenType", "issuer", "audience", "policyRevision", "verificationKeys"},
        f"config-{platform}-{environment}-trust",
    )
    origin, key_id, public_key = ENVIRONMENTS[environment]
    expected_key = {
        "keyId": key_id,
        "publicKeySec1Base64Url": public_key,
        "verifyFrom": KEY_WINDOW[0],
        "verifyUntil": KEY_WINDOW[1],
    }
    if value != {
        "contract": pin["operatorConfigContract"],
        "serviceOrigin": origin,
        "applicationId": "superconnect",
        "clientTargetId": target,
        "environment": environment,
        "sdk": {
            "name": "commercial-sdk-c",
            "version": pin["directionSdkVersion"],
            "platform": platform,
        },
        "trustedHostedFlowOrigins": [origin],
        "licenseV2Trust": {
            "tokenType": pin["directionLicenseContract"],
            "issuer": origin,
            "audience": audience,
            "policyRevision": 2,
            "verificationKeys": [expected_key],
        },
    }:
        raise ValueError(f"config-{platform}-{environment}-value")
    decode_public_key(public_key, f"config-{platform}-{environment}-key")
    return value


def validate_config_successor(config: object, pin: dict, package_set: dict) -> dict:
    config = exact_object(config, {
        "contract", "designRef", "producerHandoff", "sdkSourceGitSha",
        "runtimeEndpoint", "status", "directLicenseV2", "verificationKeyWindow",
        "productionAvailability", "deferred",
    }, "config-successor")
    producer = exact_object(config["producerHandoff"], {
        "runtimeSourceGitSha", "runtimeSourceTreeSha", "authorityGitSha",
        "authorityTreeSha", "contractPath", "contractSha256", "packageEvidencePath",
        "packageEvidenceSha256", "inspectionReceiptSha256",
    }, "config-producer")
    pin_authority = {
        "runtimeSourceGitSha": pin.get("sourceGitSha"),
        "runtimeSourceTreeSha": pin.get("sourceTreeSha"),
        "authorityGitSha": pin.get("authorityGitSha"),
        "authorityTreeSha": pin.get("authorityTreeSha"),
        "contractPath": pin.get("directionContractPath"),
        "contractSha256": pin.get("directionContractSha256"),
        "packageEvidencePath": pin.get("packageEvidencePath"),
        "packageEvidenceSha256": pin.get("packageEvidenceSha256"),
        "inspectionReceiptSha256": pin.get("inspectionReceiptSha256"),
    }
    if producer != pin_authority:
        raise ValueError("config-pin-authority")
    if (config["contract"] != CONFIG_CONTRACT or config["designRef"] != DESIGN_REF
            or producer != {
                "runtimeSourceGitSha": PRODUCER_COMMIT,
                "runtimeSourceTreeSha": PRODUCER_TREE,
                "authorityGitSha": AUTHORITY_COMMIT,
                "authorityTreeSha": AUTHORITY_TREE,
                "contractPath": PRODUCER_CONTRACT_PATH,
                "contractSha256": PRODUCER_CONTRACT_SHA256,
                "packageEvidencePath": PACKAGE_EVIDENCE_PATH,
                "packageEvidenceSha256": PACKAGE_EVIDENCE_SHA256,
                "inspectionReceiptSha256": INSPECTION_RECEIPT_SHA256,
            }
            or config["sdkSourceGitSha"] != pin["sourceGitSha"]
            or config["runtimeEndpoint"] != "POST /v1/runtime/sessions"
            or config["status"] != STATUS):
        raise ValueError("config-successor-identity")
    packages = {item["id"]: item for item in package_set["packages"]}
    if set(packages) != {value[0] for value in DIRECT.values()}:
        raise ValueError("config-package-scope")
    direct = config["directLicenseV2"]
    if not isinstance(direct, list) or len(direct) != len(DIRECT):
        raise ValueError("config-direct-count")
    seen: set[str] = set()
    for raw in direct:
        entry = exact_object(raw, {"platform", "packageId", "operatorConfigs"}, "config-direct")
        platform = entry["platform"]
        if platform not in DIRECT or platform in seen:
            raise ValueError("config-direct-platform")
        seen.add(platform)
        package_id, target, audience = DIRECT[platform]
        if (entry["packageId"] != package_id
                or packages.get(package_id, {}).get("adoption") != "IMPLEMENT"):
            raise ValueError(f"config-direct-package:{platform}")
        operators = exact_object(
            entry["operatorConfigs"], set(ENVIRONMENTS), f"config-{platform}-operators"
        )
        for environment in ENVIRONMENTS:
            validate_operator(
                operators[environment], pin, platform, target, audience, environment
            )
    window = exact_object(
        config["verificationKeyWindow"], {"verifyFrom", "verifyUntil", "status"},
        "config-key-window",
    )
    if window != {
        "verifyFrom": KEY_WINDOW[0], "verifyUntil": KEY_WINDOW[1],
        "status": KEY_WINDOW_STATUS,
    }:
        raise ValueError("config-key-window-value")
    availability = exact_object(config["productionAvailability"], {
        "policyRevision", "availabilityRevision", "releaseEligibleDirections",
        "internalEvidenceOnlyDirections", "notExecutedDirections", "result",
    }, "config-production-availability")
    if availability != {
        "policyRevision": 2,
        "availabilityRevision": 1,
        "releaseEligibleDirections": [],
        "internalEvidenceOnlyDirections": ["android>macos"],
        "notExecutedDirections": ["macos>android"],
        "result": "LOCKED",
    }:
        raise ValueError("config-production-availability-value")
    if config["deferred"] != DEFERRED:
        raise ValueError("config-deferred")
    if not re.fullmatch(r"[0-9a-f]{40}", config["sdkSourceGitSha"]):
        raise ValueError("config-source-sha")
    return {
        "direct": sorted(seen),
        "environments": sorted(ENVIRONMENTS),
        "deferred": [item["platform"] for item in DEFERRED],
        "productionReleaseEligibleDirections": [],
        "status": STATUS,
    }
