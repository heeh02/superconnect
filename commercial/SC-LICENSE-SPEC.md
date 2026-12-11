# SC-LICENSE-v1

SC-LICENSE-v1 is a compact JWS signed with ES256. It is an authorization credential, not a Store
receipt and not a peer protocol message.

## Protected header

The UTF-8 JSON object contains exactly:

```json
{"alg":"ES256","typ":"SC-LICENSE-v1","kid":"production-key-id"}
```

Unknown or duplicate fields fail. `kid` is 1–128 printable non-control characters. Compact JWS
segments use unpadded base64url. The ES256 signature is the 64-byte `r || s` form.

## Claims

The payload contains exactly:

| Claim | Meaning |
|---|---|
| `iss` | configured commercial license issuer |
| `sub` | opaque account subject; never sent to a casting peer |
| `aud` | exact platform/product audience |
| `cnf` | unpadded base64url SHA-256 thumbprint of the device public key |
| `grant` | `supporter` or `all-device` |
| `iat` | issue time, Unix seconds |
| `exp` | online refresh expiry, Unix seconds |
| `grace_until` | bounded offline expiry, Unix seconds |
| `ver` | monotonic account grant version |
| `jti` | opaque unique token identifier |

Unknown or duplicate fields fail. Tokens are at most 4096 bytes; decoded header and claims are
bounded. `iat <= exp <= grace_until`, `grace_until - exp <= 14 days`, and `iat` may be at most five
minutes ahead of the effective trusted time. The effective time is the maximum of the platform wall
clock and the last authenticated server time, preventing a local clock rollback from extending
offline use. Past `grace_until` fails closed.

## Trust and ownership

Only `services/licensing/` holds signing keys. Clients ship one or more pinned public verification
keys and select them by `kid` outside the verifier. Rotation requires an overlapping signed release
or a separately authenticated key-set update. A local Store receipt never mints a token.

The platform maps a verified grant to generic local product capabilities before creating a
`ProjectionIntent`. No token, claim or grant crosses SC-AUTH, SC-RECORD, CONTROL or capability
negotiation.
