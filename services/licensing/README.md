# Commercial license service

This service is the only authority allowed to turn a Store-server verification result into an
SC-LICENSE-v1 grant. Client receipts and Store SDK callbacks are inputs to a platform validator;
they never call the domain ledger directly.

The checked-in Rust crate currently provides:

- immutable Store transaction anchors and monotonic observation sequencing;
- provider-specific Store semantic admission for App Store non-consumable JWS claims, AppGallery
  non-consumable order claims and Microsoft Durable collection claims, with strict account,
  application, product, state, time and production-environment checks;
- an independently verified CNY product catalog whose price-observation digest is combined with the
  provider-response digest before the ledger sees an event;
- strict 8-KiB account-free Store reference DTOs and an opt-in authenticated `/v1/store/verify`
  route that rejects client account/price/grant/receipt authority, obtains Microsoft credentials
  from the server-side account binding and persists an idempotent verified event before device
  proof refresh;
- exact CNY 6 / CNY 66 offer validation;
- a fixed Resend transactional mail effect for the existing email-code owner. It uses a
  server-only sending credential and configured verified sender, sends only the account code and
  expiry notice, and never treats provider delivery as payment or grant authority;
- a direct-only production Router composition that joins Live Paddle verification, Resend email
  activation, the authenticated account middleware, SQLite ledger, device proof and signed grant
  routes without constructing placeholder App Store, AppGallery or Microsoft providers. The same
  Router exposes a fixed `/checkout` page with the configured public Live Paddle client token and
  one-time ¥6/¥66 launch buttons; completion only returns a server-verifiable transaction ID to the
  native app;
- a deployable `superconnect-license-service` process. It reads one strict non-secret production
  JSON file, loads fixed owner-only external secret files, validates the TLS certificate/key pair,
  supports a no-listen `--check` mode and gracefully joins the Rustls listener on SIGINT/SIGTERM;
- a fixed Paddle Live/Sandbox server transaction query for approved direct distribution. It uses a
  server-only Bearer credential, maps the provider customer email through the same opaque account
  subject key as email activation, verifies one completed non-recurring CNY 6 or CNY 66 checkout,
  and maps approved refunds or chargebacks before the existing direct-checkout admission layer;
- a fixed Paddle notification Router at `/v1/provider/paddle/notifications`. It verifies the exact
  raw body against the `Paddle-Signature` timestamp/HMAC secret, accepts only completed transaction
  and adjustment triggers, durably deduplicates by provider event ID before returning an empty 200
  and never trusts notification entitlement fields. A deployment-owned worker re-queries current
  transaction and adjustment state, runs normal price/account/one-time admission and applies the
  resulting event to the durable ledger with bounded retry and dead-letter handling;
- an explicit one-time-entitlement transaction invariant; subscription and consumable transactions
  are rejected even when their currency, amount and product mapping otherwise match;
- idempotent purchase/restore and refund/revocation handling;
- effective-grant recomputation, including all-device → supporter fallback;
- proof-bound device enrollment records;
- one-time, account/operation-bound P-256 device challenges for enrollment and refresh, restricted
  to a deployment-configured audience allowlist;
- strict bounded SC-LICENSE-HTTP-v1 application DTOs that exclude account/receipt fields and reject
  unknown fields, non-canonical base64url, wrong principals and replay;
- an application composition that joins externally authenticated principals, verified Store events,
  device proof and grant issuance without exposing account state to clients or peers;
- system CSPRNG-backed challenge IDs, 32-byte nonces and grant token IDs that fail closed on entropy
  errors or all-zero output and overwrite temporary random buffers;
- a bundled-SQLite state store using FULL synchronous WAL, `BEGIN IMMEDIATE`, revision CAS and a
  state checksum; Store events, devices, grant versions and pending/consumed challenges commit as
  one snapshot or roll back in memory;
- restart recovery, stale-writer conflict, write-failure rollback, durable bad-proof consumption,
  allowlist-change normalization, checksum-corruption rejection and owner-only/no-follow database
  file tests;
- fixed Axum routes for challenge, enrollment and refresh, plus the gateway-gated Store reference
  route, that require an externally injected
  `AuthenticatedAccount`, reject account/body authority, enforce JSON/body bounds and attach
  no-store/nosniff responses;
- fail-closed per-account rate limits, wall-clock regression fencing and bounded blocking-operation
  slots around SQLite work, with an executable test proving excess work is rejected instead of
  queued in-process;
- deterministic ES256 SC-LICENSE-v1 issuance with 72-hour online expiry and 14-day offline grace;
- cross-verification by the client commercial verifier.
- current HarmonyOS AppGallery ES256 `PurchaseOrderPayload` verification with canonical compact-JWS
  decoding, the exact reviewed Huawei CBG Root CA G2 trust anchor, a three-certificate `x5c` chain,
  certificate validity/CA/key-usage checks, the required noncritical IAP leaf OID, signed
  `developerPayload` account binding, exact price/state/time mapping and refund/revocation
  conversion before semantic Store admission;
- a fixed AppGallery China order-status HTTPS transport using a no-redirect, no-proxy Rustls client,
  externally supplied AppGallery Connect P-256 `.p8` credential, ES256 JWT with an exact-request-body
  SHA-256 digest, bounded response/MIME handling and strict `responseCode`/`jwsPurchaseOrder`
  decoding; the server credential's APP ID is bound both to JWT `aid` and the signed order, never to
  a client-supplied bundle string;
- strict AppGallery v3 notification request/JWS verification using the same certificate authority,
  with application, package, environment, product type, request ID and signed-time checks. A valid
  order notification creates only a deterministic latest-order refresh trigger; even a signed
  notification cannot directly mint or revoke a grant.
- an owner-only, no-symlink SQLite notification queue. Order IDs/tokens are serialized into a
  bounded owner, encrypted with externally supplied AES-256-GCM key material and authenticated
  against key ID, request ID, JWS digest and signed time. Its bounded keyring labels every row with
  the active key while retaining up to seven explicitly identified historical decrypt keys, so a
  rotation writes only the new key but does not strand old work. It provides atomic duplicate/
  conflict handling, restart-safe leases, stale-lease fencing, bounded backoff, attempt exhaustion,
  explicit dead letters, completed tombstones and retention pruning.
- a queue worker that ignores notification purchase/refund labels as entitlement authority,
  re-queries the current signed order using only the trigger's order ID/token, resolves the signed
  `developerPayload` through an injected server account authority, runs the normal product/price/
  account Store admission and atomically applies only that verified event. Provider/account/store
  outages retry with bounded exponential backoff; semantic rejection goes to dead letter.
- a separate public AppGallery notification Router at
  `/v1/provider/appgallery/notifications`. It accepts only bounded JSON POST, verifies the current
  ES256/x5c envelope, durably enqueues before returning an empty 200, treats signed `TEST` as a
  no-queue reachability probe, rejects conflicting replays and caps blocking verification/SQLite
  concurrency. It attaches no-store/nosniff headers and exposes no plaintext listener.
- an AppGallery production composition root that accepts only a strict, non-secret
  `SC-APPGALLERY-PRODUCTION-v1` JSON contract. It fixes production/CN, the exact HarmonyOS or
  Android package identity, the one-time ¥6/¥66 product IDs and prices, nonzero externally observed
  price digests, an HTTPS DNS callback ending at the fixed notification route, an absolute queue
  database path and bounded active/historical queue-key IDs. The AppGallery `.p8` and AES-256 queue
  keys can enter only through an injected managed-secret provider returning zeroizing owners; they
  cannot enter JSON, environment variables or command arguments. The composition pins the reviewed
  Huawei root digest and constructs the order gateway, exact product catalog, encrypted queue,
  notification verifier and HTTP Router as one fail-closed transaction.

The external JSON has the following shape. Angle-bracket values are operator inputs and are not a
valid production configuration until replaced; both price digests must come from archived,
independently checked Store-console observations:

```json
{
  "contract": "SC-APPGALLERY-PRODUCTION-v1",
  "application": "harmonyos",
  "environment": "production",
  "countryCode": "CN",
  "currency": "CNY",
  "packageName": "com.superconnect.pad",
  "issuerId": "<appgallery-issuer-id>",
  "applicationId": "<appgallery-app-id>",
  "keyId": "<appgallery-key-id>",
  "supporterProductId": "com.superconnect.commercial.supporter6.v1",
  "supporterPriceMinor": 600,
  "supporterPriceObservationSha256": "<64-lowercase-hex>",
  "allDeviceProductId": "com.superconnect.commercial.all-device66.v1",
  "allDevicePriceMinor": 6600,
  "allDevicePriceObservationSha256": "<64-lowercase-hex>",
  "callbackUrl": "https://<production-dns>/v1/provider/appgallery/notifications",
  "queueDatabasePath": "/private/superconnect/notifications.sqlite3",
  "activeQueueKeyId": "<kms-key-id>",
  "historicalQueueKeyIds": [],
  "maximumQueueAttempts": 12,
  "maximumBlockingOperations": 8
}
```

This file contains no `.p8`, AES key, account credential, Store receipt or grant-signing key. The
composition reports a canonical configuration SHA-256 so deployment evidence can bind the exact
non-secret configuration without publishing its secret material.

The direct-service production composition now owns the restart-safe `SC-EMAIL-ACTIVATION` pending
table in the configured commercial SQLite database. The table is additive schema owned by the
email-activation module and contains only opaque request/account facts, keyed verifiers, timestamps
and attempt counts; it shares the database's FULL-synchronous WAL policy without changing the
license ledger `user_version`. The production deployment now has a verified Resend sending domain,
restricted credential, exact-version activation/session keys and real mailbox delivery. It does not
yet provide an App Store provider gateway, production AppGallery public
domain/TLS/edge/callback configuration, App Store/Microsoft notification receivers, live Huawei Cloud
CSMS IAM/project/secret provisioning and key-retirement operations, scheduled encrypted-backup
upload/retention/restore drills, external append-only audit delivery/retention/independent
verification, queue retention/dead-letter operations, Huawei root update/revocation monitoring,
live AppGallery site evidence or public privacy/delete endpoints. Paddle Live products and
one-time CNY 6/CNY 66 prices, client token, restricted read-only credential, production composition
and public checkout are locally executed. The Paddle notification implementation is host-verified;
the Live destination, endpoint secret and delivery remain external. Paddle domain final approval, default payment link,
merchant/payout completion and real purchase/refund evidence remain external blockers.

## Direct service process

The process accepts exactly `CONFIG` or `--check CONFIG`:

```text
superconnect-license-service --check /absolute/direct-service.json
superconnect-license-service /absolute/direct-service.json
```

`deploy/direct-service.production.template.json` is the non-secret operator template.
`deploy/prepare-direct-service.sh` copies it to a new owner-private config and creates exactly seven
empty owner-private secret slots; it never generates credentials or keys. After replacing every
`REPLACE_WITH` value and provisioning those slots from the approved providers, run `--check`.
`deploy/superconnect-license-service.service` is the hardened systemd unit and always performs that
check before binding the Rustls listener.

The JSON contract is `SC-DIRECT-SERVICE-PRODUCTION-v1` and contains only public deployment facts:
issuer/key ID, bind/timeouts, database path, audiences, Paddle price IDs and observation digests,
the non-secret Live Paddle client-side token, sender identity, limits and an absolute secret-directory
path. That owner-only directory contains
these fixed files and is never committed:

```text
paddle-api-key
paddle-notification-secret
resend-api-key
email-activation-hmac-key.bin
license-signing-scalar.bin
tls-certificate-chain.pem
tls-private-key-pkcs8.pem
```

`--check` constructs the real direct service and Rustls configuration without binding a port. It
prints only the configuration and public verification-key SHA-256 digests.
`GET /` and `GET /checkout` serve the same direct purchase page: it loads Paddle.js from the fixed
Paddle CDN, opens the configured ¥6/¥66 one-time prices and sends only a validated `txn_` reference
through the `superconnect://checkout?transactionId=` callback. The page links the public product,
privacy, terms, refund and branded support destinations required for checkout-domain review. It
never mints a grant, handles email activation or trusts a local payment result.
The checked-in Router authenticates only through explicitly injected account-session middleware and
deliberately exposes no raw plaintext listener. The SQLite adapter is host-verified durable state,
not deployed infrastructure or adversarial database authentication; its authenticated audit chain
still depends on externally protected keys and retention.
