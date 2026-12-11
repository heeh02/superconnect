# Store verification admission contract

This document defines the boundary between provider-authenticated Store gateways and the
Superconnect license ledger. It does not claim that the repository contains production Apple,
Huawei or Microsoft credentials, HTTP clients or webhook endpoints.

## Invariant

Only `store_validation` may translate provider claims into `VerifiedStoreEvent`. A client receipt,
Store SDK callback, editable preference, decoded-but-unverified JWS or boolean such as
`signatureVerified=true` is not an authority result.

The production flow is:

```text
authenticated Superconnect account
        + opaque Store reference
        + provider credential
        -> provider HTTPS query / signature verification
        -> typed provider claims
        + independently verified CNY product-price observation
        -> store_validation semantic admission
        -> VerifiedStoreEvent
        -> durable ledger
        -> device-proof-bound SC-LICENSE-v1
```

The public HTTP reference never contains account, price, grant or raw receipt. Microsoft Store ID
keys and local ticket references come only from the authenticated server-side account binding. All
reference and provider-claim string owners are overwritten when dropped; framework/network buffers
remain the responsibility of the eventual provider transport implementation.

The event authority digest is the domain-separated SHA-256 of both the provider response/JWS digest
and the verified product-price observation digest. This is mandatory for Microsoft Collections,
whose ownership response does not contain the purchase price, and is applied uniformly to all
providers.

## Product catalog

`VerifiedProductCatalog` accepts only:

- App Store or AppGallery `NonConsumable` products priced exactly CNY 6.00 or CNY 66.00;
- Microsoft Store `Durable` products whose independently observed Partner Center price is exactly
  CNY 6.00 or CNY 66.00;
- a nonzero SHA-256 of that exact Store-console price observation.

The catalog cannot represent ¥666 because no `Offer` maps to that service. It also rejects
subscription and consumable product kinds, zero price evidence, wrong currency and wrong price.

Approved direct checkout follows the same rule through `ApprovedCheckoutVerifier`: the server must
verify the checkout session and its account binding through the payment provider's server API. A
browser return URL is not authority. The direct product and CNY price need their own nonzero price
observation digest and can only map to the ¥6 or ¥66 one-time offers.

### Approved-direct Paddle price observation

For each production Paddle price, the canonical observation bytes are the exact response body from
an authenticated Live `GET https://api.paddle.com/prices/{price_id}` request made with identity
content encoding. The operator must not parse, pretty-print, reorder or otherwise rewrite those
bytes before calculating SHA-256. The resulting digest is the corresponding
`supporterPriceObservationSha256` or `allDevicePriceObservationSha256` production input.

The private detached receipt records the Live endpoint, observation time, source SHA, HTTP 200 and
JSON content type, provider request identifier when present, raw-body path and SHA-256, plus an
independent dashboard observation. That semantic observation must show an active standard price,
`billing_cycle=null`, no trial, quantity exactly one, `tax_mode=internal`, no localized overrides,
and exact CNY amount `600` or `6600` for the matching product. A screenshot, hand-copied JSON,
Sandbox response or reformatted provider response is not production price authority.

## App Store

The injected `AppStoreJwsVerifier` must call the App Store Server API and verify the returned
`signedTransactionInfo` JWS certificate chain and signature before returning claims. Admission then
requires:

- production environment and bundle `com.superconnect.ipad`;
- exact transaction ID and canonical `appAccountToken` binding to the authenticated account;
- purchased, quantity-one, non-consumable ownership;
- exact product, CNY currency and signed price. Apple expresses the signed price in milliunits, so
  admission requires exact conversion to CNY minor units;
- a positive signed date, and any revocation date no later than that signed date.

The presence of a revocation date produces a revocation event. Sandbox, Family Sharing,
subscription, consumable, wrong price, missing account binding or unverified JWS fails closed.

Official references:

- <https://developer.apple.com/documentation/appstoreserverapi>
- <https://developer.apple.com/documentation/appstoreserverapi/transactioninforesponse>
- <https://developer.apple.com/documentation/appstoreserverapi/jwstransactiondecodedpayload>

## AppGallery

The injected `AppGalleryOrderVerifier` must use a provider-authenticated server query for the latest
non-consumable order and verify the returned purchase signature. Admission then requires:

- production environment and the exact AppGallery APP ID configured in the server-side JWT
  credential for the selected Android or HarmonyOS application; client bundle/package names are
  separate signed-artifact facts and are not substituted for this provider APP ID;
- exact purchase order ID, purchase token, product ID and authenticated-account binding;
- non-consumable kind, exact CNY price/currency and provider order ID;
- positive authority sequence/time and a nonzero response digest.

Purchased produces an active event; refunded or cancelled produces a revocation event. The
provider gateway owns conversion from the verified signed purchase representation to exact CNY
minor units; the admission layer independently compares it to the price catalog.

The checked-in signed-order gateway follows the current HarmonyOS contract: canonical ES256 compact
JWS, exactly three `x5c` certificates, the reviewed Huawei CBG Root CA G2 rather than the
header-supplied root alone, certificate validity/issuer/signature/basic-constraints/key-usage checks
and the required noncritical IAP leaf OID before decoding `PurchaseOrderPayload`. It maps signed
`developerPayload`, price, environment, product type, purchase/signed time and paired revocation
reason/time into typed claims. Host tests generate an ephemeral P-256 certificate hierarchy: they
prove the verification and mapping implementation, not a live Huawei chain or certificate-
revocation policy. The checked-in China site transport submits both order ID and token over fixed no-redirect HTTPS and
authenticates the exact body with the documented ES256 JWT claims. The same externally supplied
APP ID is placed in JWT `aid` and must equal the signed order's `applicationId`; the client cannot
submit or override it. Its JWT fixture proves local construction only; production credentials and
a live Huawei response remain unexecuted. The checked-in v3 notification verifier now authenticates the same
ES256/x5c envelope and signed application/package/environment/order identifiers, but emits only an
idempotency-addressable latest-order refresh trigger. This follows Huawei's instruction not to use
possibly delayed notification content as the current entitlement state. Production domain/TLS/
edge/callback configuration and worker supervision remain missing. The checked-in public Router accepts the fixed
notification path, strict JSON POST/MIME/body bounds and returns empty 200 only after signature
verification plus durable enqueue; production domain/TLS/edge/callback configuration remains
unexecuted. A checked-in SQLite queue now encrypts verified refresh
triggers with external AES-256-GCM key material and implements durable request/digest idempotency,
active/historical key-ID rotation, leases, retries, dead letters and completed tombstones.
Huawei Cloud CSMS exact-version loading and `SC-LICENSE-BACKUP-v1` encryption/empty-store restore
now exist at source/host-test level. Live IAM/project/secret provisioning, key retirement, scheduled
object-storage retention, cross-host restore drill, audit-chain export and operations remain unexecuted.
Keyed SQLite source now writes and verifies an HMAC-SHA256 state-mutation chain and exports only
revision/event/key IDs, hashes and MACs. External append-only storage, retention and independent
review of that export remain unexecuted.
The checked-in worker leases a trigger, queries the latest signed order, resolves its signed
`developerPayload` through a server account adapter, performs the same catalog/admission checks and
only then applies the event. Provider/account/sink unavailability is retried with bounded backoff;
semantic failures are dead-lettered. Tests prove that a `REVOKE` notification can still produce an
active event when the latest order is active, and a purchase notification can produce revocation
when the latest order is refunded.

Official references:

- <https://developer.huawei.com/consumer/en/doc/harmonyos-references-V14/iap-confirm-purchase-for-order-V14>
- <https://developer.huawei.com/consumer/en/hms/huawei-iap>
- <https://developer.huawei.com/consumer/cn/doc/harmonyos-references/iap-verifying-signature>
- <https://developer.huawei.com/consumer/cn/doc/harmonyos-references/iap-query-order-status>
- <https://developer.huawei.com/consumer/cn/doc/harmonyos-references/iap-jwt-description>
- <https://developer.huawei.com/consumer/cn/doc/harmonyos-references/iap-rest-common-statement>
- <https://developer.huawei.com/consumer/cn/doc/harmonyos-references/iap-server-data-model>
- <https://developer.huawei.com/consumer/cn/doc/harmonyos-references/iap-key-event-notifications>

## Microsoft Store

The injected `MicrosoftCollectionsVerifier` must authenticate to the Collections API with the
`https://onestore.microsoft.com` audience and query the beneficiary represented by the opaque Store
ID key. Admission never retains that key. It requires:

- production environment and exact local ticket/account reference;
- exact `inAppOfferToken`, one `Durable`/`Full` item, `OwnedByBeneficiary` ownership and a GUID
  transaction ID;
- an Active item whose start/end interval contains the authenticated query time, or an explicit
  Expired/Revoked/Banned item that produces revocation;
- a positive modification timestamp and a nonzero response digest.

Because Collections does not return the purchase price, admission uses only the independently
verified Partner Center price observation from `VerifiedProductCatalog`. A response cannot create a
grant without that separate evidence.

Official reference:

- <https://learn.microsoft.com/en-us/windows/uwp/monetize/query-for-products>

## Current evidence boundary

Host tests inject deterministic fake provider gateways and prove semantic admission/rejection only.
They do not prove provider authentication, certificate-chain verification, HTTP behavior, real
product IDs/prices, webhook delivery, sandbox purchase or production purchase. Those remain
`NOT_EXECUTED` until credentials and exact Store products exist.
