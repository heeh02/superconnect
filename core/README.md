# Superconnect Core

`superconnect-core` is the repository's portable protocol and decision kernel. It owns
byte-exact wire values, deterministic authentication primitives, and bounded state reducers. A
platform driver supplies semantic facts, executes returned effects, and reports completion facts
back to the reducer.

The core deliberately has no socket, async runtime, thread, clock, random-number source, credential
store, capture or codec object, display surface, input hook, UI, product tier, price, entitlement,
or private transport implementation. Product code must authorize capabilities before supplying the
fixed-width capability set. Platform code retains transport, timer execution, entropy, persistence,
media, device input, and presentation ownership.

## Stable C ABI surface

Versioned C records use `struct_size` and `api_version` prefixes. Reducer facts and effects use
fixed-width scalar fields; pointer and `size_t` fields are confined to caller-owned buffer and
capacity boundaries. Stateful reducers are exposed as opaque single-owner handles. Apply calls are
pull-style: effects and outcomes are copied into caller-owned bounded storage, no callback is
retained, and validation failures do not partially advance state or write output.

`superconnect_ffi_types.h` is the shared leaf dependency. Every module header below can be included
on its own. `superconnect_core.h` defines the frame and INPUT compatibility surface, closes its own
`extern "C"` block, and then acts as the umbrella that includes every module header:

- `superconnect_admission.h`: bounded authentication/pairing admission and active-owner handoff.
- `superconnect_auth_v1.h`: strict peer identity validation plus deterministic proof, P-256,
  ECDH/HKDF, and AES-GCM operations; callers own entropy, time, and storage.
- `superconnect_capability.h`: policy-neutral role, projection intent, and authorized capability
  negotiation, including frozen legacy fallback.
- `superconnect_connection_recovery.h`: bounded path, discovery, endpoint, dial, retry, and session
  recovery decisions; drivers perform all observations and operations.
- `superconnect_input_ownership.h`: semantic local/arming/remote/releasing ownership transitions,
  input forwarding, reset settlement, and driver release.
- `superconnect_listener_lifecycle.h`: receiver listener ownership, endpoint-generation changes,
  stale bind isolation, and bounded retry decisions without addresses or platform resources.
- `superconnect_media_ledger.h`: bounded access-unit identity and terminal outcome accounting across
  stream generations.
- `superconnect_receiver_progress.h`: bounded receiver-complete through presented progress facts,
  recovery/fatal state, and pull diagnostics without platform capabilities.
- `superconnect_media_recovery.h`: transport-independent reliable-anchor recovery with an optional
  auxiliary route and receiver acceptance/output barriers.
- `superconnect_session.h`: bounded session handshake, credential, admission, capability, streaming,
  timeout, and close orchestration using artifact identifiers rather than platform objects.
- `superconnect_video_meta.h`: strict fixed-size v1/v2 video metadata encoding and decoding.
- `superconnect_udp_video.h`: UDP v2 packet/probe codec and the reliable-keyframe reassembly
  barrier. Batch/frame views borrow Core storage; native adapters copy before mutation or free.
  Sockets, pacing, source filtering and SC-RECORD authentication remain separate responsibilities.

## FFI build profiles

Shipping platforms must link the 64-bit `ffi-release` profile. It keeps unwind enabled so every
exported entrypoint's panic guard can map an internal panic to a stable status. Cargo's ordinary
`release` profile remains `panic=abort` and is not a linkable FFI deliverable; it intentionally
cannot promise `SC_INTERNAL_ERROR` recovery. `dev-ffi` provides the same unwind contract for
boundary tests, while the panic probe is excluded from normal `ffi-release` exports.

## Wire compatibility

Core v1 frame headers are always exactly six bytes: channel, flags, then an unsigned little-endian
32-bit payload length. Both full-frame and header-only encoding reject payloads above 16 MiB before
narrowing the length. A decoder that observes an oversized declared payload or exceeds its hard
buffer limit returns `SC_FRAME_TOO_LARGE`, invalidates any borrowed view, and remains poisoned;
push/next/consume then return `SC_DECODER_POISONED` until an explicit reset.

`ScInputEventV1` has a stable 56-byte versioned C layout and encodes to the existing byte-exact
44-byte INPUT record. Its strict codec accepts only exactly 44 bytes and rejects event types above
7 or tools above 3. The unversioned input functions remain compatibility ABI and retain their
existing wire bytes.
