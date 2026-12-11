# SC-EMAIL-ACTIVATION-v1

This contract defines the shared passwordless email-account boundary used by every Superconnect
`standard` client. It is a commercial-service contract, not a casting-protocol extension. Nothing
in this document may be copied into `core/`, `proto/`, secure-connection reducers or peer
capabilities.

## Authority separation

Email control, payment and device authorization are three different facts:

```text
email code verified
        -> short-lived authenticated account session
verified Store/direct-checkout event
        -> active paid entitlement in the service ledger
device P-256 proof
        -> enrolled device identity
all three facts
        -> signed SC-LICENSE-v1 device grant
```

An email code is never a licence key and never unlocks casting by itself. A client remains locked
until the existing device-proof exchange returns a valid, device-bound `SC-LICENSE-v1` grant. A
refund, revocation, wrong device, expired grant or failed authoritative refresh remains fail-closed.

## Direct and Store flows

For direct macOS and Windows distribution, the approved checkout collects the customer's email.
After the provider verifies payment, the service may send the activation code automatically. The
installed app can also request a fresh code for the same account. In the pay-first flow, the service
normalizes the provider-returned customer email with the same deployment key used by email
activation and derives the same opaque account subject. A checkout created for an already
authenticated account may instead carry that opaque subject as provider metadata. The app never
supplies an account binding, price, currency, grant or paid flag.

HarmonyOS, iPadOS and Store Android may authenticate the email before or after their Store purchase.
Their Store adapter still submits only the minimal provider reference to `/v1/store/verify`. Email
activation must not replace a Store payment where platform policy requires Store IAP.

## Request a code

`POST /v1/account/email/code`

The request is strict JSON, at most 1 KiB, with exactly one field:

```json
{"email":"person@domain.example"}
```

The service normalizes the address through one reviewed email-address implementation, derives an
opaque account subject with a deployment-owned keyed function and hands the delivery address to an
injected mail effect. Raw email is never used as the ledger subject and never appears in logs,
metrics, audit exports or grant claims.

The response is always HTTP 202 with the same shape whether an account or payment exists:

```json
{
  "contract":"SC-EMAIL-ACTIVATION-v1",
  "requestId":"opaque-request-id",
  "expiresAtUnixSeconds":2000000600,
  "resendAfterUnixSeconds":2000000060
}
```

This generic response prevents account and purchase enumeration. Delivery failure is recorded only
as an internal typed effect; public responses do not reveal whether the address exists. Deployment
edge limits apply before application work, and application limits apply to both source network and
keyed account bucket.

## Verify a code

`POST /v1/account/email/session`

The request is strict JSON, at most 1 KiB:

```json
{"requestId":"opaque-request-id","code":"123456"}
```

The canonical code is six decimal digits, single-use and limited to five verification attempts.
Time is evaluated as whole Unix seconds: a code is accepted only while
`issuedAt <= now <= issuedAt + 600`, so its represented lifetime is at most 600 seconds. Resend is
limited to once per 60 seconds and invalidates the previous code. The production service stores
only the opaque request ID, keyed account subject, domain-separated HMAC verifier, timestamps and
attempt count in its existing SQLite database; raw email and the plaintext code are never stored.
The plaintext code has one zeroizing owner and is released only to the injected mail effect.
Delivery failure, replacement, success, expiry and attempt exhaustion remove the durable verifier.
A normal service restart preserves that verifier and its attempt/expiry state so an already
delivered code remains usable exactly once.

Success returns a short-lived account session:

```json
{
  "contract":"SC-EMAIL-ACTIVATION-v1",
  "sessionToken":"opaque-signed-session",
  "expiresAtUnixSeconds":2000001500
}
```

The session lifetime is at most 900 seconds. The token is supplied as an exact Bearer credential to
the existing account-authenticator middleware. It contains or resolves only a canonical opaque
account subject and bounded authentication times; it contains no email, code, order, price, Store
receipt, runtime grant or device identifier. Reuse after expiry, signing-key mismatch, code replay
or request replacement fails closed with the same public authentication error.

## Client state and cancellation

Every platform projects these commercial states without changing the casting runtime:

```text
locked
  -> requesting-email-code
  -> awaiting-email-code
  -> account-authenticated
  -> verifying-payment-or-restore
  -> enrolling-device
  -> refreshing-grant
  -> authorized | locked
```

Only `authorized` may create a casting composition. Leaving the activation UI cancels client-owned
requests and overwrites code buffers. A late response is accepted only when its request operation
and generation match the current activation owner.

## Required negative evidence

Host and deployment tests must cover:

- unknown email, malformed email and enumeration-resistant generic responses;
- wrong, expired, replayed, replaced and attempt-exhausted codes;
- resend throttling, clock regression and identifier exhaustion;
- delivery, secret-owner, persistence and session-signing unavailability;
- code verification without payment remaining locked;
- payment for a different account remaining locked;
- valid account plus payment without device proof remaining locked;
- refund/revocation invalidating refresh and cached authorization;
- no raw email/code in logs, durable audit export, grant, protocol or platform capability facts;
- operation/generation isolation for delayed request and verification responses.

Real sale evidence additionally requires a deployed mail sender/domain, bounce and abuse handling,
provider-verified payment, public privacy/deletion endpoints and a signed-device activation run.
