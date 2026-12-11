# Canonical secure connection runtime

This is the current migration contract for authenticated Standard connections. Byte layout remains
authoritative in `proto/protocol.md` and `proto/RECORD-SPEC.md`; product and ownership boundaries
remain authoritative in `docs/ARCHITECTURE.md`.

The cross-task API register and approval workflow are in [PROPOSAL.md](PROPOSAL.md).
This file owns detailed secure-session semantics; PROPOSAL indexes them rather than creating
another handshake implementation or changing wire bytes through a planning status.

## One portable owner

`ScSecureConnection` owns the portable composition that platforms previously assembled themselves:

```text
Frame decoder
  -> Session reducer and peer Record-version fact
  -> SC-AUTH completion
  -> PrepareRecordContext(operation, generation)
  -> Rust Record sealer/opener construction
  -> ActivateRecords(operation, generation)
  -> matching RecordsActivated completion
  -> Capability commit
  -> Ready / Streaming
```

For an untrusted LAN connection, `CapabilityCommit`, `Ready` and `Streaming` are unreachable until
the exact operation and generation have activated SC-RECORD-v1. A queued platform operation is not
a completion. Stale generation or operation completions are inert and cannot release a held
capability effect.

The explicit `trusted-local` origin is the only policy that can omit records. Store state, purchase
state, price and product tier are not inputs to this decision.

## Data plane and failure boundary

After activation, outbound CONTROL, VIDEO and INPUT are sealed before outer-frame encoding.
Inbound outer frames are opened, direction/generation/counter checked and only then routed. CONTROL
classification is performed by the canonical Rust Control Envelope decoder before a platform sees
the payload. Authenticated-session plaintext, replay, wrong direction, wrong generation, invalid
record type and media before Ready fail closed. Terminal paths dispose the sealer, opener, decoder
buffer and pending capability owner.

Before Record activation, an untrusted connection admits plaintext only for the canonical
`hello`, `hello_ack`, `auth`, `auth_ack`, `pair_secret`, `error` and graceful `bye` handshake
envelopes. Capability, media configuration, progress, recovery, text, input and keepalive CONTROL
cannot cross the Rust boundary early. Closing, Closed, Fatal and disposed sessions reject later
inbound or application data. A session that never activated Record may still encode its canonical
best-effort terminal `error`; a formerly encrypted session never falls back to plaintext. Every Rust
inbound payload owner zeroizes its allocation on rejection, consumption, cleanup or handle release.

The runtime enforces bounded transition steps: at most ten effects and exactly one exposed inbound
frame per push. Coalesced socket bytes remain in Core until the platform consumes and routes the
current frame, executes every resulting effect/completion, and calls `push(NULL, 0)` to advance the
next buffered frame. This prevents an auth ACK and a later encrypted capability record in the same
TCP read from being decoded under one stale pre-activation state. A short seal buffer reports the
required length without advancing a record counter.

Android Receiver additionally owns a bounded pre-Record byte stage. While a credential decision or
final ACK write is pending, new socket bytes do not enter Core and buffered Core bytes are not
advanced. The exact writer completion first advances the matching operation/generation and Record
activation; only then may the adapter request the next frame. Overflow, close and terminal paths
overwrite the staged bytes.

## Stable migration ABI

`core/include/superconnect_secure_connection.h` adds `ScSecureConnectionV1` without changing the
existing `ScSessionV1` ABI. It exposes versioned configuration/material/effect/snapshot/view
records and functions for session events, Record preparation/activation completions, sealing,
stream ingestion and borrowed inbound consumption. The complete target-qualified ABI manifest and
identity cover every new symbol, enum, struct size/alignment/offset and full/minimal variant.

Record material has one Rust owner after the call. The FFI overwrites its temporary copy on every
path; adapters still must overwrite their caller-owned buffer after the call. Rust Record keys are
zeroized when the unified owner is disposed.

## Platform effect boundary and current adoption

Platforms retain socket writes, timers, credential stores, capture, encode, decode, render and
input effects. They may not decide that Record is active, release capability negotiation early,
classify post-auth CONTROL independently or convert queue admission into completion.

The exact five-platform migration state is machine-readable in
`architecture/secure-connection-runtime-v1.json`. Mac and HarmonyOS now consume the combined ABI
for session, activation, TCP framing, Record and CONTROL classification. Android receiver/source,
Windows receiver/source and iPadOS receiver also consume the combined ABI in their product paths.
Role-specific negotiation support is separate: Android and Windows Source require v2, while their
receivers retain v1/v2 paths. Registry entries or codec availability do not establish role parity.
iPadOS uses one artifact owner for the active pair secret, both challenges and enrollment envelope;
Record preparation clears it with `defer`, while terminal and deinit paths repeat the same idempotent
zeroization. Source adoption remains separate from signed-artifact and device evidence, and no entry
may be promoted beyond the evidence actually executed for the current SHA.

Run `zsh tools/check-secure-connection-runtime.sh` for the focused full/minimal reducer, FFI and ABI
gate. It proves host behavior only; it is not signed-artifact, device or Store evidence.
