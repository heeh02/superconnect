# SC-LICENSE-HTTP-v1 application contract

This contract defines the authenticated request/response values consumed by the checked-in client
and Axum service Router. The Router requires the canonical account-authenticator middleware and does
not expose a plaintext listener. The checked-in Huawei Account Kit adapter locally verifies RS256
ID Tokens from an exact Bearer header against a bounded rotating JWKS owner, fixed issuer, configured
client-ID audience, subject and time window. It follows Huawei's public JWKS and local verification
contracts at `https://oauth-login.cloud.huawei.com/oauth2/v3/certs` and
`https://accounts.huawei.com`. The production adapter fixes that JWKS endpoint, rejects proxies and
redirects, enforces connect/total timeouts and bounded MIME/body parsing, performs an initial fetch,
then refreshes on an interruptible deployment-owned thread with bounded retry and synchronous join.
A Rustls-only listener now accepts an externally owned DER certificate chain and PKCS#8 private key,
selects AWS-LC explicitly, fixes TLS 1.3/1.2, bounds HTTP/1 header and request-body ingress, and
gracefully joins its deployment-owned thread. A real client ID, live ID-token sign-in, deployed
refresh-health evidence, final certificate/domain/edge controls and Internet-facing service are
still external.
The checked-in Huawei Cloud DEW/CSMS provider maps logical AppGallery, queue and TLS owners to exact
`vN` secret references and rejects `latest`. It verifies response secret/version/KMS metadata,
canonical binary-vs-string shape and value bounds; the TLS certificate chain and PKCS#8 key share
one atomic bundle. Its fixed HTTPS transport obtains `X-Auth-Token` only from an external IAM-token
owner, restricts endpoints to `https://kms.<region>.myhuaweicloud.com` and applies bounded retry.
No AK/SK, IAM token, project ID or secret value is read from the
environment or repository. Real cloud provisioning and retirement evidence are still required.
`SC-LICENSE-BACKUP-v1` seals the latest canonical application state directly from memory with an
exact CSMS backup key version and AES-256-GCM; no plaintext SQLite copy or temporary backup file is
created. Historical key IDs support deliberate rotation. Restore is empty-store-only, preserves the
source CAS revision and fails on metadata, ciphertext or key mismatch. Scheduled object-storage
upload, retention, cross-host restore exercise and audit-chain export remain deployment evidence.
Keyed SQLite deployments now append an HMAC-SHA256 `SC-LICENSE-AUDIT-v1` row in the same transaction
as every canonical state commit. Each row chains the previous revision/MAC to the new state hash and
exact CSMS audit-key ID. Opening, loading, committing and export verify the complete chain; a v2
database cannot be reopened without its active/historical audit keyring. Migration and restore are
explicit anchors. Export contains no state or account plaintext. External append-only delivery,
retention and independent verification remain unexecuted.

The Mac companion has a strict client transport for the three routes below. It uses an ephemeral
no-cookie HTTPS session, rejects redirects and bounds status, MIME and response bytes. Account
session authorization remains an injected platform boundary.

## Email account activation

The canonical passwordless account flow is `SC-EMAIL-ACTIVATION-v1` in
`commercial/EMAIL-ACTIVATION-SPEC.md`:

- `POST /v1/account/email/code` accepts only a bounded email address and always returns the same
  generic 202 response shape with an opaque request ID;
- `POST /v1/account/email/session` accepts only that request ID and the six-digit one-time code and
  returns a signed Bearer account session after successful verification;
- the account session authenticates the Store/direct-checkout, device challenge, enrollment and
  refresh routes below, but creates no entitlement by itself.

Code lifetime is at most 600 seconds, session lifetime at most 900 seconds, verification is limited
to five attempts and resend to once per 60 seconds. Codes are stored as domain-separated keyed
verifiers, cleared on every terminal path and excluded with raw email from Superconnect-owned
application logs, grant claims, audit export and the casting protocol. This does not describe the
external mail provider: Resend processes the recipient address, message body and delivery logs under
its published retention policy. The checked-in source now implements strict wire types,
durable restart-safe keyed-verifier persistence, generic Axum routes, the fixed Resend mail sender,
an HMAC-only code verifier and signed short-lived Bearer session authentication. A verified Resend
domain, restricted production API key, real mailbox delivery, exact-version activation/session key
provisioning and deployed edge abuse evidence remain external launch inputs; platform clients must
not invent alternate endpoints or DTOs.

## Authentication boundary

The account subject comes only from an already authenticated server principal. The Huawei adapter
uses only the signature-verified ID-token `sub`; unknown keys and invalid signatures or claims are
rejected, while stale, regressed or poisoned key authority is unavailable. No request body has
an `account`, `subject`, receipt or Store transaction field. Unknown and duplicate JSON fields fail.
Request bodies are bounded before parsing. A local receipt or client callback never enters the
grant ledger directly; only the provider gateway plus the semantic admission contract in
`commercial/STORE-VALIDATION-SPEC.md` may create `VerifiedStoreEvent`.
That event must carry the provider-verified `OneTimeEntitlement` purchase semantics. Subscription
and consumable events fail closed in the domain even if their CNY amount and offer ID match.

## Store purchase and restore reference

`POST /v1/store/verify` exists only when the composition root explicitly injects a
`StoreEventGateway`. The legacy/no-gateway Router does not register this route. The request is
account-free and contains exactly one minimal provider reference:

```json
{"storefront":"app-store","transactionId":"opaque-apple-transaction-id"}
```

```json
{"storefront":"appgallery","application":"harmonyos","purchaseOrderId":"opaque-order-id","purchaseToken":"opaque-token","productId":"configured-product-id"}
```

```json
{"storefront":"microsoft-store","offerToken":"configured-offer-token"}
```

```json
{"storefront":"approved-direct-checkout","checkoutSessionId":"opaque-session-id"}
```

The body is limited to 8 KiB and rejects duplicate/unknown fields, account, price, currency,
runtime grant, raw receipt and local verification flags. The Microsoft Store ID key and local
ticket reference are account credentials supplied by the authenticated server-side account-binding
adapter; accepting either from this request would allow cross-account credential injection.
For AppGallery, `purchaseOrderId` and `purchaseToken` are both required and independently bounded
to the provider's current 256-byte query limit. The signed order must bind both values exactly.
The provider APP ID is deliberately absent: the server obtains it from the externally loaded JWT
credential and requires the signed `PurchaseOrderPayload.applicationId` to match it.

The route consumes the normal authenticated-account rate budget and one bounded blocking slot. It
performs provider verification before locking the durable application, then atomically applies the
opaque `VerifiedStoreEvent`. A repeated identical provider event is successful with
`changed=false`. The response contains only `SC-LICENSE-HTTP-v1`, `verified`, `changed` and
authenticated server time; it contains no account, price, transaction, receipt, product or grant.
An accepted purchase still does not return an SC-LICENSE token: the client must complete the
existing device enrollment/refresh proof flow.

## Direct checkout page

The direct-service Router exposes the same small UTF-8 HTML purchase page at `GET /` and
`GET /checkout`, so checkout-domain review never falls through to the authenticated API router.
The page loads Paddle.js only from `https://cdn.paddle.com/paddle/v2/paddle.js`, initializes it with
the configured non-secret Live client-side token and presents exactly the configured one-time CNY
6 and CNY 66 price IDs. It links the public Superconnect product page, privacy notice, terms, refund
policy and branded support mailbox. The server-side Paddle API key remains in the external secret
directory.

The `Paddle.Initialize` `eventCallback` handles `checkout.completed` by reading the documented
`event.data.transaction_id`. It accepts only a string beginning with `txn_`, then navigates to the fixed
`superconnect://checkout?transactionId=` callback using `encodeURIComponent`. Browser JavaScript
does not submit payment claims, email/code values, receipts, grants or local entitlement state;
the native client must submit the transaction ID to `/v1/store/verify` for server-side Paddle
verification and normal device-proof/grant issuance.

## Paddle notification reconciliation

`POST /v1/provider/paddle/notifications` is unauthenticated by the Superconnect account session but
requires exactly one valid `Paddle-Signature`. The service verifies HMAC-SHA256 over the exact raw
body and bounded timestamp before parsing JSON. It accepts only `transaction.completed`,
`adjustment.created` and `adjustment.updated`, extracts only provider event and transaction IDs,
and durably deduplicates by event ID before returning an empty `200`.

The notification payload never mints or revokes a grant. A deployment-owned worker leases the
trigger and calls the fixed Paddle transaction query with customer and adjustments. Only that
current provider response passes through the canonical one-time product, price, account and state
admission before normal durable ledger application. Pending or temporarily unavailable provider
state retries with bounded backoff; semantic rejection dead-letters. Refund or chargeback
recomputation therefore uses the same authority path as an authenticated restore, without letting an
unsolicited notification clear an account-deletion tombstone.

## Device challenge

`POST /v1/device/challenge` receives exactly:

```json
{"operation":"enroll","audience":"com.superconnect.mac"}
```

`operation` is `enroll` or `refresh`. The audience must be in the deployment allowlist. The
checked-in service material generator supplies a random challenge ID and cryptographically random
32-byte nonce from the operating-system CSPRNG; callers cannot supply either through JSON. The
application returns `SC-LICENSE-HTTP-v1`, the operation, audience,
challenge ID, unpadded base64url nonce, expiry and authenticated server time. Challenge lifetime is
bounded to at most five minutes by the application layer.

## Enrollment and refresh proof

`POST /v1/device/enroll` and `POST /v1/grants/refresh` receive exactly:

```json
{
  "challengeId":"opaque-id",
  "publicKeySEC1Base64URL":"unpadded-base64url",
  "signatureDERBase64URL":"unpadded-base64url"
}
```

The public key is the 65-byte uncompressed P-256 SEC1 point. The DER signature is at most 80 bytes
and verifies the canonical `SC-DEVICE-PROOF-v1` message. Padded, non-canonical or oversized
base64url fails. A wrong authenticated principal cannot consume another account's challenge.

Enrollment returns the device-key thumbprint, whether the durable state changed and authenticated
server time. Refresh additionally requires an active Store-derived grant and returns a signed
SC-LICENSE-v1 token plus authenticated server time. Refund or revocation prevents refresh; replayed
proofs fail because the challenge is single-use.

## Required production adapters

The checked-in application layer still requires all of the following before deployment:

- production Huawei client ID configuration, live sign-in and deployed JWKS refresh-health evidence,
  final certificate/domain rotation and edge-level unauthenticated abuse limits;
- bounded retry on generated identifier collision and stale-writer reconciliation policy;
- managed database deployment, encrypted backup/restore and authenticated audit history for the
  checked-in transactional SQLite state contract;
- App Store/Microsoft HTTP and signature gateways, verified Store-console price observations and
  provider notification verification; the checked-in AppGallery path fixes the China HTTPS order-query
  endpoint, signs a five-minute ES256 JWT whose `digest` covers the exact JSON request bytes, rejects
  redirects/proxies/wrong status/MIME/oversized or ambiguous responses, then verifies the current
  ES256 PurchaseOrderPayload JWS through its exact pinned Huawei root, three-certificate `x5c` chain
  and required IAP leaf OID;
- production AppGallery issuer/app/key identifiers, live CSMS provisioning/rotation, Huawei root update
  monitoring, certificate revocation policy and live authenticated site evidence; none of the
  secret or environment-specific values are checked in;
- production AppGallery public domain/edge controls/callback configuration, live worker health supervision
  and operational retention/backup/dead-letter handling. The checked-in public Router fixes
  `POST /v1/provider/appgallery/notifications`, verifies before durable enqueue and returns an empty
  200 only after success. The v3 verifier returns only a
  refresh trigger and deliberately cannot alter the ledger; its checked-in SQLite queue encrypts
  trigger payloads with an externally supplied AES-256-GCM keyring, labels rows with the active key
  ID, retains bounded historical decrypt keys and implements durable idempotency, lease recovery,
  retry and tombstone semantics, but no production KMS adapter/key-retirement operator. Its worker queries
  Huawei current order state, resolves only the signed developer payload to an authenticated
  account, runs normal Store admission and treats delayed notification type/subtype as non-authority.
  Its deployment-owned thread handle supports interruptible shutdown and synchronous join, including
  a non-detaching Drop fallback;
- the checked-in production composition root accepts only non-secret production/CN configuration,
  exact ¥6/¥66 one-time AppGallery products and nonzero price-observation digests, a canonical HTTPS
  callback, absolute queue path and bounded key IDs. It loads `.p8` and queue AES keys only through
  an injected zeroizing secret-provider interface, pins the reviewed Huawei root digest and creates
  the order gateway, catalog, verifier, encrypted queue and notification Router together. A real
  concrete CSMS source now supplies those secret interfaces through exact versions; real IAM,
  project/secret provisioning, key retirement procedure and deployed callback/TLS evidence remain required;
- production signing-key loading/rotation, audit logs, deletion/privacy endpoints and China
  reachability evidence.

Synthetic adapters may exercise the application in tests but cannot load a production signing key
or mint a production grant.
