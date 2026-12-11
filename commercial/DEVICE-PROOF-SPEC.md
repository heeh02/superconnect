# SC-DEVICE-PROOF-v1

SC-DEVICE-PROOF-v1 proves possession of the platform device key before enrollment or grant
refresh. The account subject is obtained from the authenticated service session and is never
accepted from this message or sent to a casting peer.

The service issues a cryptographically random 32-byte nonce and an opaque unique challenge ID,
bound server-side to the authenticated account, operation and audience. A challenge expires within
five minutes and is consumed by the first matching account/operation submission, including a bad
signature. Wrong-account and wrong-operation attempts do not consume another principal's challenge.
The audience must also be present in the service deployment's explicit allowlist; clients sign only
when it exactly matches their trusted product configuration.

The device signs these bytes with ECDSA P-256/SHA-256 and returns the X9.62 DER signature plus its
65-byte uncompressed SEC1 public key:

```text
"SC-DEVICE-PROOF-v1"                  18 bytes
0x00                                  domain separator
operation                             u8: enroll=1, refresh=2
audience_length                       u16 big-endian
audience                              UTF-8, 1..128 bytes
challenge_id_length                   u16 big-endian
challenge_id                          UTF-8, 1..128 bytes
nonce                                 32 bytes
expires_at_unix_seconds               u64 big-endian
device_public_key_sec1                65 bytes, 0x04 || X || Y
```

The service recomputes `SHA-256(device_public_key_sec1)` as the SC-LICENSE `cnf` thumbprint. An
enrollment proof can register that thumbprint only after the account already has a verified Store
transaction. A refresh proof can issue a grant only when the same thumbprint remains enrolled and
the Store-derived effective grant remains active. Refund or revocation therefore prevents refresh;
the client fails closed when its already-issued bounded grant expires.

The challenge ID, nonce, timestamps and proof receipt are service-private evidence. None enters
Superconnect Core, `proto/`, SC-AUTH, SC-RECORD or peer capability exchange.
