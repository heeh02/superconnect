# G2 proposal: connect HarmonyOS Store purchases to CommercialPlatform

Status: **APPROVED_FOR_IMPLEMENTATION / NOT_DEPLOYED**, decision 2026-09-13. Requester: G2
`qa-release-owner`.
Commercial owner and B with the existing Harmony owner agree that the gap is real and this is the
smallest useful integration boundary. Project-control approved G2-S1 in main authority commit
`548f401e4f9c8cb9071ba0c5d1f9396d627eca55`. No new shared interface is implemented by this
document, and the approval does not prove provider registration, deployment or device behavior.

## Concrete failure and verified source

HarmonyOS `cea042689bc8348fcab3ccd39aca17ea840386b5` still sends its legacy Store DTO to
`/v1/store/verify` on the retired license origin. It performs native IAPKit purchase and restore,
but this cannot reach the actual CommercialPlatform payment authority.

CommercialPlatform `893545331d8083cbc11c5a9862e7636f4dcf0921` has no `/v1/store/verify` route and
no Huawei IAP provider. Its SDK pin `bb1960fb3957d746f0e23bb2b319c82bcb66b344` Runtime v1 and the
current Runtime v2 support hosted flows and device challenges but no native Store action,
purchase-account binding or Store-reference submission. Its email/session DTO is also different.
An origin substitution, DNS change or old-service revival would not fix the missing contract.

The commercial owner verified `commercial-runtime-api/src/contract.rs` and the routes in
`commercial-http/src/lib.rs`; Harmony owner verified `CommercialStoreReferenceTransport.ets`,
`AppGalleryIapEffect.ets`, `AppGalleryPurchaseCoordinator.ets` and `CommercialEmailActivation.ets`.
These are owner-reviewed source facts, not provider or device acceptance.

## Approved decision input

Extend the existing CommercialPlatform Runtime/SDK facade with an explicitly negotiated Store
capability and versioned typed actions/results, and implement its Huawei server adapter. Keep the
three existing Direct clients on their unchanged Runtime contract. Use the current ledger,
entitlement, device-proof and SC-LICENSE components; do not add a second authorization service,
generic payment framework or casting Core API.

| Owner | Implementation boundary after approval |
|---|---|
| Commercial owner | Version/capability negotiation, purchase context, typed Store-reference submission/result, Huawei authoritative provider verification and notifications; existing durable ledger and license issuance |
| Existing Harmony owner through B | Native IAPKit effects and exact raw response preservation, explicit DTO mapping, Store completion and restore orchestration; existing HUKS/Asset safety and user UI |
| G2 | Actual AGC app/product/environment/signing/public authentication identifiers, account and release evidence, real purchase/restore/revocation coordination |
| Website owner | Approved public checkout/legal/download/update hosting only |

Approved design identifiers: application `superconnect`; clientTarget
`superconnect.harmonyos.appgallery`; bundle `com.superconnect.pad`; license audience
`com.superconnect.harmony`. The approved production origin/issuer design value is
`https://commercial.geminihe.org`; Sandbox uses its independent existing origin and keys only
after actual Huawei environment mapping is established. These design identifiers are not evidence
of registered provider configuration or an approved release. The commercial owner chooses and
records the concrete negotiated schema/SDK version before
the native implementation consumes it; no Store fields may be slipped into an old enum/JSON bag.

## Required behavior

1. Account control precedes issuance of a Store purchase context. The platform maintains a stable
   opaque account binding for `applicationUserName`, separate from the short-lived
   `developerPayload` purchase context. The latter binds environment, application and clientTarget.
   Exact official field encoding/length/API constraints must be confirmed before freezing DTOs.
2. A typed native action reaches the existing IAPKit effect. The two existing NONCONSUMABLE SKU
   identifiers are compatible identities, not prices. Actual CNY 28/68 mapping comes from AGC;
   no CNY 666 product may grant runtime access. The AppGallery target has no Direct-checkout fallback.
3. The client submits an untrusted Store reference: purchase token, product ID, and an explicit
   `purchaseOrderId` to server `orderId` mapping. When required by the verified provider contract,
   preserve and submit the original `jwsPurchaseOrder`, not a re-encoded decoded payload. Current
   native parsing discards that raw value and must be adapted by its owner.
4. The Huawei server adapter queries/verifies authoritative provider data, exact app/product,
   environment, signature and persistent account binding before writing the existing BillingFact
   and Entitlement. Client parsing labels, redirects, email control and HTTP success are never
   payment proof.
5. Return explicit `durableAccepted` and `canFinish` semantics distinct from `changed`. An already
   accepted valid purchase is idempotently finishable. Client `requiresFinish` is an obligation
   hint, not permission to unlock or a substitute for the platform result.
6. Restore queries CURRENT_ENTITLEMENT and UNFINISHED through the same authoritative path. Merge
   duplicate completion obligations with logical OR and retain fresh-purchase obligations. A valid
   historical purchase does not require its expired short-lived context to match a new context;
   restoration uses authoritative original transaction data and durable account binding.
7. Failed `finishPurchase` retains the Store completion obligation without revoking an accepted
   entitlement or permanently blocking legitimate account/device-grant restoration. A successful
   finish alone never grants access. Retry/cancellation ownership and persistence use the existing
   runtime/native owners, without an unbounded retry framework.
8. Refund/revocation notifications enter the existing ProviderInbox and undergo the verified
   provider policy before changing entitlement state. Refreshed device-bound SC-LICENSE must deny
   revoked access. Existing offline-expiry policy remains explicit; do not erase unrelated G1 data.

## Validation and external inputs

Before accepting a candidate, exercise authentic purchase-reference rejection, wrong app/product/
environment/account binding, duplicate acceptance, restored old purchases, unfinished obligations,
provider retry, finish failure and revoke-to-license-denial through the real production-shaped
server/SDK/native consumer. Direct-client regression must show unchanged behavior. Focused tests
must run on 5070; these proposed-interface tests are NOT_EXECUTED. Harmony tools retain the named
Mac exception. No hosted runners are used.

Actual service/device tests additionally require real AGC app/project IDs, IAP merchant/service
activation, exact product status/prices, selected API version/region and public authentication/key
identifiers, signer/profile bindings, allowed test account and official Sandbox rules. Secret
material stays with the commercial/signing owner. Do not use Android HMS IAP credentials or old
RSA/OAuth documentation as HarmonyOS IAPKit authority.

The Store adapter may be source-qualified with explicit missing external evidence. Real Live
payment, legal declarations, signing, physical-device purchase/restore/revocation, AppGallery
availability and N-to-N+1 remain separately required before G2 completion or public release.
