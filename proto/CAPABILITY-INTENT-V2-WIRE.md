# Capability Intent transaction wire v2

Status: additive and active for the Mac source and private receiver plus the Harmony, Android and
Windows receivers when both peers explicitly advertise capability-intent version `2`.

The v1 `capabilityEnvelope` remains available. A peer that omits the independent
`capabilityIntentNegotiationVersion: 2` advertisement uses the established v1 path; once both peers
select v2, malformed profile or transaction input fails closed and never downgrades mid-session.

## Boundary

This schema carries one already-resolved capability-intent transaction. It deliberately does not
carry the product or peer capability profiles required to configure the v2 Rust reducer. The
independent additive
[`capability_intent_profile_v2`](CAPABILITY-INTENT-PROFILE-V2-WIRE.md) contract defines that
advertisement. Implementations must not infer the missing six-axis profiles from v1 capability
bits.

The codec is value-only. On every active path, the canonical Rust core performs strict JSON
encoding/decoding and advances negotiation; platform adapters only map fixed ABI records and carry
the returned CONTROL bytes unchanged.

`automatic` is a local draft policy, not an unresolved transport that platforms may interpret
differently. Before the first offer, Rust intersects the product and peer transport profiles. It
selects `lowest_latency` when both advertise it, otherwise `reliable` when both advertise that;
without a common concrete transport, configuration is rejected. Consequently, a coherent active
offer/selection/commit emits a concrete value. The codec still recognizes `automatic` so standalone
wire validation remains explicit, but the current reducer never originates it.

This concrete-selection rule is the pre-release v2 baseline. Development builds that originated
`automatic` in an active offer/selection/commit must be upgraded with the other participants; no
compatibility claim is made for those pre-release transactions.

## Strict flat object

Every field below is required exactly once. Unknown fields, duplicate fields, missing fields,
escaped keys/values, non-ASCII input, trailing data, and non-scalar values are rejected. Encoders
emit the fields in the order shown, without whitespace:

| Field | Wire domain |
| --- | --- |
| `type` | literal `capability_intent_v2` |
| `kind` | `offer`, `selection`, `commit` |
| `generation` | canonical non-zero UInt64 decimal **string** |
| `negotiationVersion` | JSON integer `2` |
| `offererRole` | `source`, `sink`, `relay` |
| `selectorRole` | `source`, `sink`, `relay` |
| `projection` | source-topology domain below |
| `transport` | transport-preference domain below |
| `localRole` | role axis of the phase payload: offerer for offer, selector for selection/commit |
| `sourceTopology` | `extend`, `mirror`, `primary`, `application` |
| `sinkPresentation` | `windowed`, `fullscreen`, `picture_in_picture` |
| `inputPolicy` | `view_only`, `remote_control`, `request_control` |
| `transportPreference` | `reliable`, `lowest_latency`, `automatic` |
| `topology` | `direct`, `local_multi_peer`, `relayed` |

`generation` is a string so ArkTS/JavaScript never rounds values above `2^53`. Leading zeroes,
`"0"`, a JSON number, and values above `18446744073709551615` are invalid.

## Cross-field invariants

- `offererRole` and `selectorRole` differ.
- for `offer`, `localRole == offererRole`; for `selection` and `commit`,
  `localRole == selectorRole`. This exactly preserves the current reducer/C ABI message
  orientation.
- `projection == sourceTopology`.
- `transport == transportPreference`.
- `localRole == relay` requires `topology == relayed`.

The relay vector locks the reserved codec/domain representation only. The current two-party v2
configuration does not complete a relay handshake, so this document makes no relay reachability
claim. The generation-91 source/sink offer-selection-commit vectors are the coherent transaction
that can map to the current reducer/C ABI; they use the concrete `lowest_latency` result selected
from two full transport profiles.

## Golden contract

[`capability-intent-v2-vectors.json`](capability-intent-v2-vectors.json) is the shared source of
truth for canonical encodings and fail-closed cases. Rust, Swift, ArkTS, and Kotlin pure codecs
consume the same file. A platform adapter must not introduce a copied vector set or a second
semantic oracle; it must replay these vectors.
