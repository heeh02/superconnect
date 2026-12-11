# Capability intent profile advertisement wire v2

Status: additive and active for the Mac source and private receiver plus the Harmony, Android and
Windows receivers when both peers explicitly advertise capability-intent version `2`.

## Purpose and boundary

`capability_intent_profile_v2` advertises the sender's already product-authorized six-axis
capability profile. A receiver may use the decoded profile only as a `PeerCapabilityProfile` fact
for a future v2 negotiation. It must never infer this profile from v1 capability bits.

The schema contains no price, tier, entitlement name, operating-system identity, device model, or
driver fact. Product composition remains responsible for removing capabilities before encoding.
The wire codec does not make an entitlement decision and cannot add a capability.

This schema remains independent of the transaction schema. Each active Session sends its local
already-authorized profile first, binds both profiles to the offerer's generation, and only then
starts the Rust v2 transaction. The platform codec does not choose a capability or execute a reducer
effect. Peers without the independent v2 hello advertisement retain the v1 path.

## Strict flat object

Every field is required exactly once. Unknown fields, duplicate fields, missing fields, escaped
keys or values, non-ASCII input, trailing data, and non-scalar values are rejected. Encoders emit
the fields in the order below without whitespace:

| Field | Wire domain |
| --- | --- |
| `type` | literal `capability_intent_profile_v2` |
| `schemaVersion` | JSON integer `2` |
| `generation` | canonical non-zero UInt64 decimal **string** |
| `senderRole` | `source`, `sink`, `relay` |
| `localRoleBits` | non-zero known local-role bits as canonical UInt64 decimal string |
| `sourceTopologyBits` | non-zero known source-topology bits as canonical UInt64 decimal string |
| `sinkPresentationBits` | non-zero known sink-presentation bits as canonical UInt64 decimal string |
| `inputPolicyBits` | non-zero known input-policy bits as canonical UInt64 decimal string |
| `transportPreferenceBits` | non-zero known transport-preference bits as canonical UInt64 decimal string |
| `topologyBits` | non-zero known topology bits as canonical UInt64 decimal string |

Canonical decimal strings contain only ASCII digits, have no leading zero, fit UInt64, and are not
zero. Each axis value may contain multiple known bits but may not contain a bit from another axis or
an unknown/reserved bit. The six values are unioned without reinterpretation to form the receiver's
peer profile.

`senderRole` identifies the sender's role for the generation and its corresponding bit must be set
in `localRoleBits`. The profile may advertise additional product-authorized roles; equality is not
required. Generation binds the fact to one session generation and must not be reused for another.

## Golden contract

[`capability-intent-profile-v2-vectors.json`](capability-intent-profile-v2-vectors.json) is the
shared source of truth for canonical encodings and fail-closed inputs. Rust, Swift, and ArkTS pure
codecs consume the same file. No platform adapter may create a second semantic oracle.
