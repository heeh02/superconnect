# SC-ACCOUNT-DELETION-v1

This contract governs deletion of the commercial Superconnect account. It is not part of the
casting protocol and never changes peer capabilities, Rust session reducers or product tiers.

## User contract

Every product that creates an email-controlled Superconnect account exposes an easy-to-find
`Delete account and licence data` action. Apple-family and other native products initiate it in
the app. The direct service also publishes `/account/delete` so a user can make the same request
without an installed app.

The confirmation copy must distinguish account deletion from a Store or Paddle refund. Deletion:

- removes all Superconnect device bindings and pending device-proof challenges;
- supersedes the effective grant and prevents new grant issuance;
- removes the local email session, signed-grant cache and pending checkout reference after the
  server confirms completion;
- stops an active casting runtime and returns the product to `locked`;
- does not cancel, refund or erase records that a payment provider or applicable law requires it
  to retain.

The licence service retains only the opaque account tombstone and transaction integrity facts
needed to prevent a deleted account or an unsolicited provider notification from minting a grant.
It stores no raw email. A user-authenticated, provider-verified restore may recreate commercial
access only with an account-control session issued strictly after the latest deletion request.
Every device must enroll again and no old device secret or signed grant is revived.

## Canonical HTTP operation

```http
POST /v1/account/delete
Authorization: Bearer <SC-EMAIL-ACTIVATION-v1 session>
Content-Type: application/json

{"confirm":true}
```

The JSON body is exact and rejects missing, false, unknown or account-identifying fields. Success
is idempotent:

```http
204 No Content
Cache-Control: no-store
```

Authentication failure, malformed input, rate limiting, state conflict and service unavailability
use the existing `SC-LICENSE-HTTP-ERROR-v1` response contract. A button click or queued HTTP task is
not completion; clients clear local authority only after the exact authenticated request returns
204.

## Durable state transition

```text
authenticated deletion request
    -> increment grant version
    -> clear device bindings
    -> clear pending proof challenges
    -> effective grant = none
    -> restore-after epoch = authenticated session issuance time
    -> persist deleted tombstone through compare-and-swap
    -> 204
```

Ordinary AppGallery/Store server notifications may update retained transaction/refund facts while
the account is deleted, but cannot remove the tombstone or authorize casting. Only an authenticated
`/v1/store/verify` operation using a provider-verified current entitlement and an account session
issued strictly after the latest deletion may restore the account. This rejects both a second
device's old session and a provider verification that began before deletion but completed after
the 204 response. The restored account starts with no enrolled devices.

Already issued offline tokens on another device cannot be remotely erased from that device. The
server supersedes them through the monotonic grant version and rejects future refresh; clients must
refresh when online. Release evidence must not claim instant remote erasure during the documented
offline grace period.

## Platform effect boundary

Each platform owns only:

1. native destructive confirmation;
2. the authenticated HTTPS request;
3. local session, grant and checkout-reference cleanup after 204;
4. runtime shutdown and `locked` UI projection.

Platforms do not decide transaction retention, synthesize success, issue refunds or send deletion
facts to a peer. Missing production service configuration keeps the action unavailable and cannot
fall back to local-only deletion while representing the account as deleted.

## Evidence

Source/host evidence must cover strict request shape, authentication, idempotence, durable restart,
deleted-account grant rejection, rejection of an in-flight old-session restore, acceptance of a
new-session verified restore and platform cleanup only after 204.
Public HTTPS reachability, monitored support response, real provider restore/refund, signed artifact
and physical-device results remain separate evidence levels.
