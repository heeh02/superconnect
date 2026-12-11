#!/usr/bin/env python3
"""Validate the 28/68/666 commercial contract without granting any entitlement.

Stable historical offer identifiers are not price labels and remain unchanged.
"""

from __future__ import annotations

import argparse
import json
import re
import sys
from pathlib import Path
from typing import Any

TOOLS_DIR = Path(__file__).resolve().parent
if str(TOOLS_DIR) not in sys.path:
    sys.path.insert(0, str(TOOLS_DIR))

from commercial_offerings_activation import validate_acquisition_and_activation
from commercial_offerings_directions import validate_direction_authorization
from commercial_offerings_platforms import validate_platform_adoption
from commercial_offerings_products import validate_planned_products
ROOT = Path(__file__).resolve().parents[1]
DEFAULT_CONTRACT = ROOT / "architecture" / "commercial-offerings-v1.json"
EXPECTED_OFFERS = {
    "supporter-6": {
        "displayNameZhHans": "电脑投屏档",
        "priceMinor": 2800,
        "commercialType": "one-time-digital-entitlement",
        "saleChannel": "store-iap-or-approved-direct-checkout",
        "runtimeGrant": "supporter",
        "inherits": [],
        "requiredDeliverables": {
            "base-casting",
            "low-latency-transport",
            "local-ink-feedback",
            "mac-primary-display",
            "supporter-badge",
            "priority-feedback",
            "desktop-to-mobile-four-directions",
        },
    },
    "all-device-66": {
        "displayNameZhHans": "四平台互联档",
        "priceMinor": 6800,
        "commercialType": "one-time-digital-entitlement",
        "saleChannel": "store-iap-or-approved-direct-checkout",
        "runtimeGrant": "all-device",
        "inherits": ["supporter-6"],
        "requiredDeliverables": {
            "supported-device-role-switching",
            "supported-source-receiver-directions",
            "multi-device-orchestration",
            "symmetric-role-authorization",
            "four-platform-twelve-cross-directions",
        },
    },
    "custom-request-666": {
        "displayNameZhHans": "自提需求档",
        "priceMinor": 66600,
        "commercialType": "one-time-feasibility-service",
        "saleChannel": "separate-service-contract",
        "runtimeGrant": None,
        "inherits": [],
        "requiredDeliverables": {
            "one-requirement-feasibility-review",
            "priority-development-when-feasible",
        },
    },
}
EXPECTED_PLATFORMS = {"harmonyos", "android", "ipados", "windows"}
REQUIRED_SERVICE_PATHS = {
    "services/licensing/src/domain.rs",
    "services/licensing/src/email_activation.rs", "services/licensing/src/email_activation/key.rs",
    "services/licensing/src/email_activation/owner.rs", "services/licensing/src/email_activation/session.rs", "services/licensing/src/email_activation/wire.rs",
    "services/licensing/src/issuer.rs",
    "services/licensing/src/proof.rs",
    "services/licensing/src/api.rs",
    "services/licensing/src/api/store_reference.rs",
    "services/licensing/src/entropy.rs",
    "services/licensing/src/persistence.rs",
    "services/licensing/src/domain/snapshot.rs",
    "services/licensing/src/http_server.rs", "services/licensing/src/http_server/account_auth.rs", "services/licensing/src/http_server/account_deletion.rs",
    "services/licensing/src/http_server/email_activation.rs",
    "services/licensing/src/http_server/rate_limit.rs",
    "services/licensing/src/http_server/store_route.rs",
    "services/licensing/src/store_gateway.rs",
    "services/licensing/src/store_validation.rs",
    "services/licensing/src/store_validation/app_store.rs",
    "services/licensing/src/store_validation/app_gallery.rs",
    "services/licensing/src/store_validation/direct_checkout.rs",
    "services/licensing/src/store_validation/microsoft_store.rs",
    "services/licensing/src/provider_gateway.rs",
    "services/licensing/src/provider_gateway/app_gallery.rs",
    "services/licensing/src/provider_gateway/app_gallery_http.rs",
    "services/licensing/src/provider_gateway/app_gallery_http_tests.rs",
    "services/licensing/src/provider_gateway/app_gallery_jws.rs",
    "services/licensing/src/provider_gateway/app_gallery_notification.rs",
    "services/licensing/src/provider_gateway/app_gallery_notification_queue.rs",
    "services/licensing/src/provider_gateway/app_gallery_notification_queue/crypto.rs",
    "services/licensing/src/provider_gateway/app_gallery_notification_worker.rs", "services/licensing/src/provider_gateway/app_gallery_notification_supervisor.rs", "services/licensing/src/deployment/app_gallery_worker.rs", "services/licensing/src/deployment/huawei_account_jwks.rs", "services/licensing/src/deployment/https_server.rs", "services/licensing/src/deployment/huawei_cloud_csms.rs", "services/licensing/src/deployment/huawei_cloud_csms/http.rs", "services/licensing/src/deployment/huawei_cloud_csms/parse.rs",
    "services/licensing/src/provider_gateway/app_gallery_notification_http.rs",
    "services/licensing/src/domain/tests.rs", "services/licensing/src/http_server/huawei_account.rs", "services/licensing/src/persistence/backup.rs", "services/licensing/src/persistence/restore.rs", "services/licensing/src/persistence/application.rs", "services/licensing/src/persistence/audit.rs", "services/licensing/src/persistence/audit/keys.rs",
    "services/licensing/tests/entropy.rs",
    "services/licensing/tests/email_activation.rs", "services/licensing/tests/email_activation_http.rs",
    "services/licensing/tests/persistence.rs", "services/licensing/tests/license_backup.rs", "services/licensing/tests/license_audit.rs",
    "services/licensing/tests/http_concurrency.rs",
    "services/licensing/tests/http_router.rs", "services/licensing/tests/http_account_middleware.rs", "services/licensing/tests/huawei_account_auth.rs", "services/licensing/tests/huawei_account_jwks_refresh.rs", "services/licensing/tests/https_server_runtime.rs", "services/licensing/tests/huawei_cloud_csms.rs",
    "services/licensing/tests/http_store_route.rs",
    "services/licensing/tests/store_gateway.rs",
    "services/licensing/tests/store_reference.rs",
    "services/licensing/tests/store_validation.rs",
    "services/licensing/tests/store_validation_direct.rs",
    "services/licensing/tests/provider_app_gallery.rs",
    "services/licensing/tests/provider_app_gallery_notification.rs",
    "services/licensing/tests/provider_app_gallery_notification_queue.rs",
    "services/licensing/tests/provider_app_gallery_notification_worker.rs", "services/licensing/tests/provider_app_gallery_notification_supervisor.rs",
    "services/licensing/tests/provider_app_gallery_notification_http.rs",
    "services/licensing/tests/support/mod.rs",
    "services/licensing/tests/support/app_gallery_fixture.rs",
    "services/licensing/tests/support/app_gallery_notification_fixture.rs",
    "services/licensing/examples/generate_exchange_vector.rs", "services/licensing/examples/probe_huawei_account_jwks.rs",
    "commercial/test-vectors/sc-license-service-exchange-v1.json",
    "commercial/trust/huawei-cbg-root-ca-g2-public.txt",
    "commercial/trust/README.md",
    "commercial/ACCOUNT-DELETION-SPEC.md", "commercial/DEVICE-PROOF-SPEC.md", "commercial/EMAIL-ACTIVATION-SPEC.md",
    "commercial/LICENSE-SERVICE-HTTP-SPEC.md", "commercial/STORE-VALIDATION-SPEC.md",
}
REQUIRED_SERVICE_CAPABILITIES = {
    "transaction idempotency and sequence fencing",
    "domain rejection of subscription and consumable transactions regardless of matching price",
    "proof-bound device enrollment", "SC-LICENSE-BACKUP-v1 AES-256-GCM in-memory encrypted state backup with CSMS active and historical key owners tamper rejection and empty-store exact-revision restore", "SC-LICENSE-AUDIT-v1 HMAC-SHA256 state mutation chain with CSMS key rotation migration and restore anchors downgrade rejection full-chain verification and plaintext-free export",
    "one-time account and operation bound P-256 enrollment and refresh challenges",
    "deployment-configured license audience allowlist",
    "strict bounded account-free SC-LICENSE-HTTP-v1 application DTOs",
    "authenticated-principal enrollment and grant-refresh composition",
    "system CSPRNG challenge nonce, challenge ID and grant token ID generation with zeroization",
    "SQLite FULL-synchronous WAL state store with immediate-transaction compare-and-swap",
    "atomic rollback or durable one-time challenge consumption across restart and write failure",
    "allowlist-change pending-challenge normalization committed through revision compare-and-swap",
    "state corruption hash, owner-only file mode and symlink rejection",
    "fixed Axum device challenge, enrollment and refresh routes requiring injected authenticated principals", "canonical account authenticator middleware rejects preinjected principals strips Authorization and partitions limits by verified account", "Huawei Account Kit RS256 ID-token authenticator verifies strict Bearer shape issuer audience subject lifetime signature and bounded monotonic daily JWKS rotation", "fixed Huawei Account Kit JWKS HTTPS transport rejects proxy redirects wrong MIME oversized responses and owns retry refresh shutdown and join outside request execution", "Rustls-only AWS-LC HTTPS listener fixes TLS 1.3 and 1.2 rejects plaintext bounds header and body ingress and gracefully joins its deployment-owned server thread", "Huawei Cloud CSMS exact-version provider binds secret name version KMS metadata and canonical value type for AppGallery queue backup audit and atomic TLS owners through a fixed bounded HTTPS IAM-token transport",
    "SC-EMAIL-ACTIVATION-v1 bounded restart-safe SQLite one-time code owner generic HTTP routes opaque subject HMAC-only verifier signed short-lived Bearer session replay five-attempt expiry resend clock and concurrency fences with zeroizing plaintext buffers", "SC-ACCOUNT-DELETION-v1 authenticated exact 204 route durably removes device bindings clears pending proofs supersedes grants preserves a deleted transaction tombstone and rejects pre-deletion sessions or in-flight provider results until a newly issued account session performs provider verification and fresh device enrollment", "public direct-service account deletion page uses the one-time email session and canonical deletion route without persisting the session token",
    "bounded JSON body and MIME enforcement, security headers, per-account rate limits and clock-regression fence",
    "bounded spawn-blocking concurrency around the durable SQLite application",
    "executable rejection of excess blocking work without in-process queueing",
    "deterministic Rust-generated Mac license-service exchange vector",
    "SC-LICENSE-v1 ES256 issuance cross-verified by the client verifier",
    "provider-specific one-time Store semantic admission with account, product and state binding",
    "domain-separated provider response and verified price-observation digest binding",
    "strict account-free Store reference HTTP route with durable idempotent event application",
    "server-side Microsoft Store ID key and authenticated account-binding composition",
    "AppGallery ES256 PurchaseOrderPayload verification with exact pinned Huawei root x5c chain leaf OID signed developer-payload price state and revocation mapping",
    "fixed AppGallery China HTTPS order query with no redirects ES256 JWT exact-body digest authentication and bounded response parsing",
    "AppGallery v3 ES256 x5c notification verification producing deterministic order-refresh triggers without direct ledger authority",
    "owner-only nofollow SQLite AES-256-GCM AppGallery notification queue with active-key and historical-key-ID rotation request-digest idempotency lease recovery backoff dead-letter and completed tombstones",
    "AppGallery notification worker re-queries latest signed order resolves signed developer-payload through server account authority applies only Store-admitted events and classifies retry versus dead-letter", "supervised notification processor fences clock regression propagates fatal queue errors counts outcomes and provides deployment-owned thread start shutdown join and Drop lifecycle without detached work",
    "fixed public AppGallery notification Router returns empty 200 only after ES256 x5c verification and durable enqueue with strict MIME body concurrency and security headers",
    "strict AppGallery production composition accepts only non-secret production/CN exact-product price-observation callback queue configuration and injects zeroizing external .p8/AES secret owners before constructing the provider catalog encrypted queue verifier and Router",
}
REQUIRED_RELEASE_PATHS = {
    "qa/contracts/release-manifest-v3.schema.json",
    "qa/contracts/mac-companion-evidence-v1.schema.json", "tools/tests/test_companion_evidence.py",
    "qa/contracts/requirement-review-service-evidence-v1.schema.json", "tools/tests/test_requirement_review_service_evidence.py",
    "qa/contracts/storefront-evidence-v3.schema.json",
    "qa/storefronts/commercial-v2.json",
    "tools/release_core_abi.py",
    "tools/release_manifest_v3.py",
    "tools/release_manifest_v3_artifacts.py",
    "tools/release_manifest_v3_base.py",
    "tools/release_manifest_v3_copy.py",
    "tools/release_manifest_v3_publish.py",
    "tools/mac_release_manifest_v3.py",
    "tools/harmony_release_manifest_v3.py",
    "tools/android_standard_release_inspector.py",
    "tools/android_release_manifest_v3.py",
    "tools/windows_release_receipt.py",
    "tools/windows_release_manifest_v3.py",
    "tools/ipados_release_manifest_v3.py",
    "tools/storefront_attestation.py",
    "tools/storefront_evidence.py",
    "tools/storefront_evidence_identity.py",
    "tools/storefront_readiness.py",
    "tools/check-standard-storefronts.py",
    "tools/tests/test_release_manifest_v3.py",
    "tools/tests/test_mac_release_manifest_v3.py",
    "tools/tests/test_harmony_release_manifest_v3.py",
    "tools/tests/test_android_standard_release_inspector.py",
    "tools/tests/test_android_release_manifest_v3.py",
    "tools/tests/test_windows_release_receipt.py",
    "tools/tests/test_windows_release_manifest_v3.py",
    "tools/tests/test_ipados_release_manifest_v3.py",
    "tools/tests/test_storefront_evidence.py",
    "tools/tests/test_storefront_evidence_identity.py",
    "tools/tests/test_standard_storefront_claims.py",
}
REQUIRED_RELEASE_CAPABILITIES = {
    "exact supporter and all-device one-time product identity",
    "per-offer nonzero Store price-observation SHA-256 binding from commercial authority into release-manifest v3",
    "custom-request-666 exclusion from runtime release manifests",
    "Storefront and platform product ID authority binding",
    "per-artifact signature inspection receipt and Core ABI target identity",
    "SC-SECURE-CONNECTION-v1 and authenticated record compatibility binding",
    "content-addressed artifact verification and publish-once output",
    "Mac notarized companion v3 base binder with canonical inspection receipt",
    "Mac to HarmonyOS v3 signed artifact binder with independent reinspection",
    "Android v3 signed APK inspector and binder with native build identity",
    "Windows-native MSIX inspection receipt and cross-platform v3 binder",
    "iPadOS v3 signed IPA binder with App Store identity reinspection",
    "grant-specific typed Store evidence binds separate one-time CNY 28 and CNY 68 price observations and release manifests to one artifact and Mac companion",
    "independent purchase restore refund revoke install and upgrade transaction attestations for each grant",
    "typed Mac companion evidence requires one validated Storefront binding and exact signed artifact identity",
    "typed CNY 666 service evidence is independent from Store artifacts and cannot create a runtime grant",
}
FORBIDDEN_CORE_COMMERCIAL = re.compile(
    r"(?:[¥￥]|\bCNY\b|priceMinor|supporter-6|all-device-66|custom-request-666|"
    r"commercial\.supporter|commercial\.all-device)",
    re.IGNORECASE,
)

class ContractError(ValueError):
    pass

def require(condition: bool, code: str) -> None:
    if not condition:
        raise ContractError(code)

def object_by_id(values: Any) -> dict[str, dict[str, Any]]:
    require(isinstance(values, list), "offerings-not-array")
    result: dict[str, dict[str, Any]] = {}
    for value in values:
        require(isinstance(value, dict), "offering-not-object")
        identifier = value.get("id")
        require(isinstance(identifier, str) and identifier, "offering-id-invalid")
        require(identifier not in result, f"offering-id-duplicate:{identifier}")
        result[identifier] = value
    return result

def validate_contract(value: Any) -> None:
    require(isinstance(value, dict), "contract-not-object")
    require(value.get("schemaVersion") == 1, "schema-version")
    require(
        value.get("contractId") == "SC-COMMERCIAL-OFFERINGS-v1",
        "contract-id",
    )
    require(value.get("productFamily") == "standard", "product-family")
    require(value.get("currency") == "CNY", "currency")
    require(value.get("freeTier") is False, "free-tier-must-be-false")

    validate_acquisition_and_activation(value, require)
    validate_direction_authorization(value.get("directionAuthorization"), require)

    offers = object_by_id(value.get("offerings"))
    require(set(offers) == set(EXPECTED_OFFERS), "offering-set")
    for identifier, expected in EXPECTED_OFFERS.items():
        offer = offers[identifier]
        require(
            set(offer)
            == {
                "id",
                "displayNameZhHans",
                "priceMinor",
                "commercialType",
                "saleChannel",
                "runtimeGrant",
                "inherits",
                "deliverables",
                "promiseBoundary",
            },
            f"offering-keys:{identifier}",
        )
        require(offer.get("priceMinor") == expected["priceMinor"], f"price:{identifier}")
        require(
            offer.get("displayNameZhHans") == expected["displayNameZhHans"],
            f"display-name:{identifier}",
        )
        require(
            offer.get("commercialType") == expected["commercialType"],
            f"commercial-type:{identifier}",
        )
        require(offer.get("saleChannel") == expected["saleChannel"], f"channel:{identifier}")
        require(offer.get("runtimeGrant") == expected["runtimeGrant"], f"grant:{identifier}")
        require(offer.get("inherits") == expected["inherits"], f"inherits:{identifier}")
        deliverables = offer.get("deliverables")
        require(isinstance(deliverables, list), f"deliverables:{identifier}")
        require(
            expected["requiredDeliverables"].issubset(set(deliverables)),
            f"deliverables-incomplete:{identifier}",
        )
        require(bool(offer.get("promiseBoundary")), f"promise-boundary:{identifier}")

    validate_planned_products(value.get("plannedStoreProducts"), EXPECTED_PLATFORMS, require)

    license_contract = value.get("license")
    require(isinstance(license_contract, dict), "license")
    require(license_contract.get("priceClaimsForbidden") is True, "price-claim-forbidden")
    require(license_contract.get("offlineGraceDays") == 14, "offline-grace")
    require(
        license_contract.get("invalidOrExpiredBehavior") == "locked-no-casting",
        "invalid-license-behavior",
    )
    token_claims = set(license_contract.get("tokenClaims") or [])
    require("runtime-grant" in token_claims, "runtime-grant-claim")
    require(not {"price", "currency", "store-product-id"} & token_claims, "commercial-token-claim")
    service = license_contract.get("serviceImplementation")
    require(isinstance(service, dict), "service-implementation")
    require(service.get("implementationStatus") == "PARTIAL", "service-status")
    require(service.get("verificationStatus") == "HOST_VERIFIED", "service-verification")
    require(service.get("hostGate") == "tools/check-commercial-license-service.sh", "service-gate")
    implementation_paths = set(service.get("implementationPaths") or [])
    require(REQUIRED_SERVICE_PATHS.issubset(implementation_paths), "service-paths-incomplete")
    implemented = set(service.get("implemented") or [])
    require(
        REQUIRED_SERVICE_CAPABILITIES.issubset(implemented),
        "service-capabilities-incomplete",
    )
    require(bool(service.get("missing")), "service-missing")

    boundary = value.get("authorityBoundary")
    require(isinstance(boundary, dict), "authority-boundary")
    require(boundary.get("forbiddenRoots") == ["core/", "proto/"], "forbidden-roots")

    release = value.get("releaseManifest")
    require(isinstance(release, dict), "release-manifest")
    require(release.get("contract") == "superconnect.release-manifest", "release-contract")
    require(release.get("version") == 3, "release-version")
    require(release.get("implementationStatus") == "PARTIAL", "release-status")
    require(release.get("verificationStatus") == "HOST_VERIFIED", "release-verification")
    require(release.get("hostGate") == "tools/check-release-manifest-v3.sh", "release-gate")
    require(
        REQUIRED_RELEASE_PATHS.issubset(set(release.get("implementationPaths") or [])),
        "release-paths-incomplete",
    )
    require(
        REQUIRED_RELEASE_CAPABILITIES.issubset(set(release.get("implemented") or [])),
        "release-capabilities-incomplete",
    )
    require(bool(release.get("missing")), "release-missing")

    adoption = value.get("platformAdoption")
    require(isinstance(adoption, dict), "platform-adoption")
    require(set(adoption) == {"macos", *EXPECTED_PLATFORMS}, "platform-adoption-set")
    for platform, state in adoption.items():
        require(isinstance(state, dict), f"platform-adoption:{platform}")
        require(
            state.get("implementationStatus") in {"IMPLEMENTED", "PARTIAL", "PENDING"},
            f"platform-implementation:{platform}",
        )
        require(
            state.get("verificationStatus") in {"NOT_EXECUTED", "HOST_VERIFIED"},
            f"platform-verification:{platform}",
        )
        require(isinstance(state.get("implementationPaths"), list), f"platform-paths:{platform}")
        if state.get("implementationStatus") in {"PARTIAL", "PENDING"}:
            require(bool(state.get("missing")), f"platform-missing:{platform}")
    validate_platform_adoption(adoption, require)

def scan_core_boundary(root: Path) -> None:
    for relative in (Path("core"), Path("proto")):
        base = root / relative
        for path in sorted(base.rglob("*")):
            if not path.is_file() or path.suffix in {".a", ".o", ".so", ".dylib"}:
                continue
            try:
                text = path.read_text(encoding="utf-8")
            except UnicodeDecodeError:
                continue
            match = FORBIDDEN_CORE_COMMERCIAL.search(text)
            if match:
                raise ContractError(
                    f"commercial-authority-in-portable-core:{path.relative_to(root)}:{match.group(0)}"
                )

def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--contract", type=Path, default=DEFAULT_CONTRACT)
    parser.add_argument("--root", type=Path, default=ROOT)
    parser.add_argument("--skip-core-scan", action="store_true")
    args = parser.parse_args()
    try:
        value = json.loads(args.contract.read_text(encoding="utf-8"))
        validate_contract(value)
        if not args.skip_core_scan:
            scan_core_boundary(args.root.resolve())
    except (OSError, json.JSONDecodeError, ContractError) as error:
        print(f"commercial_offerings:FAIL:{error}", file=sys.stderr)
        return 1
    print("commercial_offerings:PASS:28-68-666:no-free:core-isolated")
    return 0

if __name__ == "__main__":
    raise SystemExit(main())
