# Low-latency media: implementation and measurement

The product target is responsive, clear casting. This document describes the current Mac/Harmony
optional UDP path and measurement requirements, not a measured latency guarantee for every system.
One Standard product serves ¥28/¥68 authorization; transport policy never uses a price or Store tier.

## Current path

Rust `core/src/udp_video/` owns the packet/probe codec and reassembly barrier. Mac
`SuperconnectPrivateUdp/` and Harmony `entry/src/standard/ets/` own native UDP effects and copy
borrowed Core outputs before crossing native callback or worker boundaries.
When a late fragment completes both N and an already buffered N+1, receivers drain all contiguous
ready frames in the same datagram callback. They do not wait for N+2 to release an already complete
frame. This removes a delivery wait; only device measurements establish the end-to-end gain.
TCP carries CONTROL, INPUT and reliable recovery anchors. Optional UDP carries eligible video
records after capability/availability negotiation. Other currently maintained platform paths use
reliable TCP; consult the platform matrix before advertising a transport.

The sender first seals complete video through SC-RECORD, then fragments the encrypted record.
The receiver reassembles it and opens it through Rust before decoder delivery. An IP/source filter
does not replace record authentication. Byte-level packet/record authority is in
`../proto/protocol.md`, `../proto/RECORD-SPEC.md` and protocol vectors.

Bound buffering by frame dependency and byte/time budgets. After a reference-chain gap, discard
dependent video until a reliable anchor can restore decoding. Anchor preparation, real local write,
receiver acceptance/output and displayed presentation are distinct facts. A keyframe request alone
does not prove a complete canonical recovery transaction.

Inspect `HostMediaRouter`, `HostMediaRecoveryController`, `UdpVideoTransport`,
Harmony `ReceiverMediaRuntime` and `OptionalMediaAuxiliary` for the active route.
The architecture registry records incomplete recovery consumers; experimental/WIP changes do not
close those entries.

## Measure before changing policy

Record resolution, codec, bitrate, display/capture/encode/presentation frequencies, hardware encoder
identity, unique source frame IDs, queue age/depth and drops. Keep real capture PTS; generated/idle
frames are counted separately. See [FR120.md](FR120.md).

Measure at least first-frame, capture-to-presentation, input round-trip, recovery time and sustained
operation under the same artifact/device pair. Report distributions and workload, not a single
best number. Local network-stack completion and decoder submission are not network delivery or
visible output. Host fixtures cannot establish physical end-to-end latency.

High-refresh, HEVC/HDR, tiles, FEC and interpolation need their own implemented native paths and
device measurements before being exposed. Start with a demonstrated bottleneck. Do not tune
unbounded retries/queues to hide a broken frame dependency or a software encoder fallback.

## Checks

`tools/check-protocol.sh` includes the retained `tools/check-protocol-private.sh` entry. It checks
Swift vectors and imports the production Harmony Standard ArkTS wrapper against its actual NAPI
bridge and a host Rust archive; lifecycle fixtures check the surrounding worker decisions.
This is host adapter evidence, not a Harmony device or end-to-end latency measurement. Use actual
device acceptance in [RELEASING.md](RELEASING.md) for those claims.

`tools/check-mac-source-private-receiver-loopback.sh` also requires real VideoToolbox encoding and
decoding through the canonical encrypted source/receiver path. It verifies decoded frame identity
and render submission, with `presented` deliberately absent. Generated pixels and an in-memory
transport make this a native composition check, not a physical latency benchmark.
