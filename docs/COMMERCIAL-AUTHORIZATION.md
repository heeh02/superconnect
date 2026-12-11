# Commercial authorization boundary

The approved 2026-09-10 policy is ¥28, ¥68 and ¥666, with Paddle as the active direct-payment route.
`architecture/commercial-offerings-v1.json` is the implementation's machine contract; the payment
owner must migrate it and its consumers under MONETIZATION before claiming new-price readiness.
This document describes the authorization boundary, not proof of that migration or Live activation.
SC-LICENSE-v1 below remains the existing selected-format description. The approved commercial-only
v2 direction successor and its compatibility constraints are in
[PROPOSAL C1-L2](PROPOSAL.md#c1-l2-signed-direction-authorization); approval is not deployment.
The 2026-09-14 direction clarification is authoritative in
[MONETIZATION section 2](MONETIZATION.md#2-三个档位的真实边界): Supporter is desktop-to-mobile
casting; AllDevice is the active four-platform bidirectional scope, subject to release evidence.

## One binary family, two runtime grants, one separate service

Paid platforms ship the `standard` family. The 2026-09-23 FOSS-P1 free preview is an explicit,
bounded composition separate from this paid authorization chain, not a fake grant or debug bypass.
There is no protocol tier, paid codec or paid cryptographic mode. See MONETIZATION section 1.

- `supporter` is the verified runtime grant behind the ¥28 offering.
- `all-device` inherits `supporter` and is the verified runtime grant behind the ¥68 offering.
- ¥666 is a separate requirement-review service. It produces no runtime grant and is never sent to
  a device, protocol peer or Store purchase adapter.

A Store acquisition shell with no grant is not a Free edition: it cannot start a casting session.
Self-building the MIT source is a licence right, not a commercial receipt; FOSS-P1 needs its own
approved source/artifact scope and does not mutate existing purchased rights.

## Authorization sequence

```text
Store purchase or approved direct checkout
        -> provider-server verification
email one-time code
        -> short-lived account session
        -> commercial license service
device P-256 possession proof
        -> signed device-bound grant
        -> platform secure storage
        -> composition-root entitlement projection
        -> authorized ProjectionIntent
        -> universal ScSecureConnectionV1 runtime
```

The license service owns account, order, refund, restore and device-binding state. Platform purchase
adapters own Store SDK effects. The composition root maps a verified grant to generic product
capabilities. Rust receives only an already-authorized intent; it never receives a price, SKU,
account, receipt, transaction or tier name.

`commercial/EMAIL-ACTIVATION-SPEC.md` is the canonical passwordless account contract. A six-digit
email code proves temporary control of one opaque account only; it is not a licence key and cannot
unlock casting. Direct macOS and Windows downloads use approved provider checkout plus that email
session. Store platforms may bind the same email account, but must keep their policy-required IAP.
Every Standard commercial channel still needs an active provider-verified ledger event, device proof and signed grant.
Raw email, code and account session facts remain outside the casting protocol and capabilities.

### Direct Runtime SDK composition

macOS and Android Direct can explicitly select the pinned external SDK in `commercial/sdk/`.
Its Rust `CommercialClient` owns the HTTPS runtime session and Hosted Portal progression. Native
adapters own browser/foreground effects, the persistent installation identity, P-256 key operations
and secure grant storage. They use the SDK's canonical proof-message helper, never reconstruct the
challenge protocol. `active` plus `screen_cast` is necessary but insufficient: the existing local
SC-LICENSE verifier must accept the issuer, key ID, audience, device and time bounds before caching
or authorizing casting. Returning to the foreground revalidates cached authorization; a transient
network failure does not erase a still-valid signed grant.

The operator's `commercial-runtime-config.json` selects this path. Its device fields are supplied
by the native owner, not the operator file. An absent file keeps the currently deployed legacy
composition; an invalid explicit file does not silently fall back. AppGallery/StoreKit adapters
remain on their existing purchase/restore flow. D4-R1's reviewed Windows consumer is delivered in
candidate 69891617 and its 8b35638c successor: native CNG/DPAPI ownership, local verification and
Runtime v1 Hosted/locked operation have reported build/connection evidence. Device activation and
full casting remain unverified. A compiled SDK or configured URL does not prove payment or grant.
Explicit deletion v2 remains separately version-gated and not deployed; do not require old v1
Mac/Android configurations to upgrade or send v2 to the current v1 service. See PROPOSAL for the
exact stage and compatibility decisions; there is no duplicate native account state machine.

The following legacy HTTP contracts continue to describe Store and legacy Direct consumers; they
must not be reimplemented inside the new SDK adapter as a second commercial state machine.

`commercial/ACCOUNT-DELETION-SPEC.md` is the canonical deletion contract. An authenticated
`POST /v1/account/delete` with exact `{"confirm":true}` removes device bindings, pending proofs and
effective authorization, advances the grant version and persists a deleted account tombstone. A
platform clears its local session, cached grant and pending checkout reference only after the
service returns 204, then stops casting and projects `locked`. Ordinary provider notifications
cannot revive a deleted account; only an authenticated `/v1/store/verify` using a current
provider-verified entitlement and an account-control session issued strictly after the latest
deletion may restore it, and every device must enroll again. The direct service also publishes
`/account/delete` for the required web deletion path.

New sales use provider-verified one-time ¥28 and ¥68 offers. Preserve verified legacy purchases
under their original offer/price mapping and existing grant; the price change alone is not revocation.
Matching currency and price are not sufficient: subscription and consumable transactions are
rejected before ledger mutation, so no monthly/yearly mapping can become a runtime grant.

Device enrollment and refresh use `commercial/DEVICE-PROOF-SPEC.md`: a one-time service challenge
is bound to the authenticated account, operation and audience, and the platform signs the canonical
bytes with its device P-256 key. This proves key possession only. It cannot create a grant without
an active Store-server-verified transaction in the service ledger.

The Mac companion now composes that transport-neutral contract end to end: it requests an exact
operation/audience challenge, signs it with the Data Protection Keychain device key, verifies the
returned enrollment thumbprint, and passes a refresh token to the pinned Rust verifier before
caching or unlocking. The transport is injected at the composition root and owns external account
authentication; neither challenge nor proof bodies contain an account identifier. The Mac client
now owns exact HTTPS routes, request/response bounds, JSON MIME enforcement, redirect rejection and
an ephemeral no-cookie URL session. Its injected account-session authorizer cannot change the URL,
method, body or protected headers. A real account-session provider and production endpoint are still
absent, so this remains host-level client composition rather than deployed purchase/restore evidence.

On the service side, `AccountSessionAuthenticator` is the only canonical middleware boundary that
may convert external session headers into `AuthenticatedAccount`. It rejects a pre-populated
principal, distinguishes rejected from unavailable authentication, removes Authorization before
route execution and leaves rate limiting keyed by the verified account. The concrete Account Kit or
OIDC provider remains available for platform-native login. The shared email path must first issue a
short-lived signed session under `SC-EMAIL-ACTIVATION-v1`, then pass through the same middleware.
The production direct-service composition has strict routes, a bounded code owner, signed session
authenticator and a restart-safe SQLite pending-code table in the existing commercial database.
That table stores only opaque request/account facts, a domain-separated keyed verifier, timestamps
and the five-attempt counter; raw email and plaintext codes never enter it. Host tests prove
restart, one-time consumption, replay rejection, attempt exhaustion and expiry. A deployed mail
sender, exact-version activation-key owner and live deployment evidence remain external and
`NOT_EXECUTED`.

Local Store receipts, debug menus, defaults, registry values and editable files are not authority.
Offline use is allowed only by a still-valid signed grant and its bounded 14-day grace. An invalid,
expired, revoked or unverified state fails to `locked-no-casting`; it never falls back to a Free
casting mode.

## Capability mapping

| Grant | Product capabilities | Explicit exclusions |
|---|---|---|
| `supporter` | macOS/Windows source to HarmonyOS/Android receiver; low-latency/high-quality casting and applicable existing extras | reverse mobile-to-desktop, desktop-to-desktop, mobile-to-mobile and unverified directions |
| `all-device` | everything in `supporter`, plus role switching across the active four platforms | directions lacking capture-to-presentation and recovery proof; deferred clients are not release claims |
| none | account, purchase and restore UI only; no casting session | every media/input/connection intent |

The implementation may know that `all-device` authorizes a broader local intent. Peer capability
negotiation still reports only real platform and runtime facts. A purchase cannot make an OS API
exist and cannot convert a pending adapter into an implemented capability.
Authorize the actual directed session at composition, not just the local role or a visible button.
Reuse verified grant projection and existing trustworthy peer facts. G2 and the commercial owner
must identify any missing authority before consumers change; no new casting wire/API is approved
by this commercial clarification. Regression acceptance covers the four Supporter directions,
denied reverse/same-category directions, AllDevice directions, locked state and legacy restoration.
Both grants retain the same security and available media quality; paid tier does not authorize
unsupported native input. Stable offer/grant IDs and valid existing purchases remain preserved.

## ¥666 service boundary

The ¥666 offering buys one requirement feasibility review and, only if feasible and accepted, a
priority development slot. It does not guarantee implementation, timing, Store acceptance or a
particular technical result. Illegal, privacy-invasive, security-breaking, Store-prohibited and
platform-impossible requests are excluded.

Before this service can be sold, the user must approve separate terms, refund/cancellation language,
an intake form and the public checkout destination. The app may link to ordinary support, but must
not represent ¥666 as an in-app unlock.

The current owner-approval drafts are `commercial/REQUIREMENT-REVIEW-SERVICE-TERMS.md` and
`commercial/REQUIREMENT-REVIEW-INTAKE.md`. They are version `draft-2026-08-30` and remain
`OWNER_APPROVAL_REQUIRED` / `NOT_FOR_SALE`; they contain no public URL, email or unverified
business identity. They must not be treated as sale authorization until the owner approves the
terms, the payment-before-disclosure page, the refund path and the independent evidence packet.

Machine readiness is separate from Store submission and uses
`superconnect.requirement-review-service-evidence.v1`. Policy receipts require an independent human
reviewer; public checkout/support ownership may additionally use an independent collector. The
canonical identity fixes CNY 66600, one-time feasibility review, separate-service sale channel and
`runtimeGrant=null`, so no service dossier can authorize an app session.

## Evidence required before sale

- every active channel exposes exact CNY 28.00 and CNY 68.00 one-time products;
- Store product identifiers or approved direct-checkout price identifiers are reserved and recorded;
- the deployed email path demonstrates delivery, expiry, replay/attempt limits and generic
  enumeration-resistant responses without logging raw address/code;
- purchase, pending, cancel, restore, refund and revocation are exercised in the Store sandbox;
- account deletion is exercised in-app and through the public web path, survives service restart,
  removes device bindings and requires fresh provider verification plus device enrollment to restore;
- the backend verifies each Store transaction server-to-server and issues a signed grant;
- every platform validates signature, device binding, expiry, offline grace and revocation;
- the release artifact contains no local self-grant path;
- ¥68 advertises only signed-device-proven directions;
- purchase/install/upgrade evidence binds the exact source SHA, artifact hash, signer and listing.
