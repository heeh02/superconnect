# SC-RECORD-v1

SC-RECORD-v1 is the canonical authenticated record layer for every post-auth
Superconnect CONTROL, VIDEO, and INPUT payload. Platform code owns transport
and secret storage; the Rust core alone derives record keys and seals or opens
wire bytes.

## Inputs and key schedule

Each direction has a distinct sealer and opener. Construction requires:

- the exact 32-byte pair secret produced by SC-AUTH-v1;
- an exact 32-byte session context that is unique to the authenticated session;
- a non-zero 64-bit session generation;
- direction 1 (initiator to responder) or 2 (responder to initiator);
- a maximum plaintext length from 1 through 16 MiB.

The session context is SHA-256 over the following exact transcript. Peer IDs
use the SC-AUTH-v1 UTF-8 grammar and each is preceded by its little-endian u16
byte length. Challenges are the exact 32-byte responder challenge from
`hello_ack` followed by the exact 32-byte initiator challenge from `auth`:

```
ASCII "SC-RECORD-CONTEXT-v1" || 0
u16le initiator_peer_id_length || initiator_peer_id
u16le responder_peer_id_length || responder_peer_id
responder_challenge || initiator_challenge
```

The session generation is the context's first eight bytes interpreted as a
little-endian u64, except the all-zero value maps to 1. Platforms must call the
canonical core context function rather than reimplementing this transcript.

Each direction and record type has a distinct 32-byte AES key. It is
HKDF-SHA256 with the session context as salt, the pair secret as input key
material, and this 24-byte info value:

```
bytes 0..12   ASCII "SC-RECORD-v1"
byte  12      0
byte  13      direction
byte  14      record type
byte  15      0
bytes 16..24  session generation, little-endian
```

The nonce is 12 bytes: four zero bytes followed by the record counter in
big-endian order. Every direction/type tuple has an independent counter and
replay window. This prevents unordered UDP VIDEO delivery from invalidating
ordered TCP CONTROL without reusing a key/nonce pair. Each counter begins at 1
and never wraps; exhaustion is a hard failure.

## Record bytes

Every record is exactly `32 + plaintext_length + 16` bytes:

| Offset | Size | Field |
|---:|---:|---|
| 0 | 4 | ASCII magic `SCR1` |
| 4 | 1 | version `1` |
| 5 | 1 | type: CONTROL=1, VIDEO=2, INPUT=3 |
| 6 | 1 | direction: initiator-to-responder=1, responder-to-initiator=2 |
| 7 | 1 | authenticated channel-specific frame flags |
| 8 | 8 | session generation, little-endian and non-zero |
| 16 | 8 | record counter, little-endian and non-zero |
| 24 | 4 | plaintext length, little-endian |
| 28 | 4 | reserved, must be zero |
| 32 | variable | AES-256-GCM ciphertext |
| end-16 | 16 | AES-256-GCM tag |

The complete 32-byte header is additional authenticated data. Any valid-field
header change, ciphertext change, or tag change must fail authentication.

## Receive policy

An opener accepts a record only after all structure and authentication checks
pass, then commits that record type's counter. A counter must be strictly
greater than the highest authenticated counter for the same direction/type
tuple. This permits forward gaps (for packet loss), permits independent
CONTROL/VIDEO/INPUT delivery, and rejects replay or late reordering within a
type. Failed parsing or authentication never advances state.

The API must preserve caller output on every error. A length-query or
buffer-too-small response must not consume the record. Platform code must not
send plaintext CONTROL, VIDEO, or INPUT after authentication succeeds.
