# Harmony decoded-frame presentation evidence

## Runtime boundary

Harmony keeps `Presented` at zero unless the platform reports scan-out for the exact decoded frame.
`OH_VideoDecoder_RenderOutputBuffer` is only a render submission. The decoder therefore records
`RenderCalled` and immediately retires the bounded observation with `ObservationEnded`; it does not
send `SC_RECEIVER_PROGRESS_EVENT_PRESENTED` and does not project `MediaAnchorPresented` into the UI.
Consequently, a Harmony device dossier that self-reports runtime `presented.status=measured` is a
contract contradiction and is rejected, even if its source string says `displayFeedback`.

This boundary applies equally to `RenderOutputBufferAtTime`, XComponent `onFrame`, DisplaySync and
NativeVSync. A clock tick after a submission does not prove which buffer, if any, reached the panel.

## SDK audit

The local audit used the DevEco OpenHarmony native SDK API 24, release `6.1.1.125`. The relevant
headers were:

- `multimedia/player_framework/native_avcodec_videodecoder.h`: both render functions return whether
  the buffer was submitted to the output Surface. The timed variant explicitly permits buffers for
  the same VSync to be dropped; it exposes no per-buffer presentation completion.
- `ace/xcomponent/native_interface_xcomponent.h`: `RegisterOnFrameCallback` reports component frame
  timestamps only and carries no codec buffer index, PTS, generation or source-frame identity.
- `native_vsync/native_vsync.h`: callbacks report a display timing signal, not buffer consumption or
  scan-out.
- `native_window/external_window.h`: `SET_DESIRED_PRESENT_TIMESTAMP` is a scheduling request made
  before a producer flush; it is not a completion callback.

Future SDKs may add a suitable public feedback API. It is acceptable only if its callback can be
fenced by decoder generation and unambiguously joined to the echoed PTS/source frame. Merely naming
a callback `onFrame`, `present` or `VSync` is insufficient.

## Optical fallback contract

`qa/contracts/optical-presentation-evidence-v1.schema.json` defines the only current fallback. It is
Harmony-only and can supplement a device-evidence run whose runtime `presented.status` remains
`unavailable`; it never rewrites that runtime counter.

A qualifying dossier binds all of the following:

1. one release-manifest v2 paid `standard` graph, exact source SHA, final Harmony HAP hash and bundle;
2. exact session hash and nonzero receiver generation;
3. raw independent-camera video hash and capture-media timebase;
4. an observer binary hash and its immutable raw output hash;
5. a watermark burned into the Mac video pixels before encode, carrying the session hash,
   generation, source-frame ID and sender monotonic time;
6. a separate camera-to-sender clock calibration with at least three independent physical sync
   events, a median offset and residual no greater than 50 ms; projection frames cannot calibrate
   their own latency clock;
7. a first observation within one second, then at least five periodic advancing observations over at
   least five seconds, with no gap over one second and causality checked using that independent offset;
8. a separate reviewer attestation over the optical payload, video, clock calibration, observer and
   raw output hashes;
9. a valid SSH Ed25519 signature from an active independent reviewer pinned in
   `qa/trust/optical-reviewers-v1.json`.

The watermark must be part of the encoded desktop pixels. A Harmony ArkUI label placed above the
Surface, a decoder output callback, `RenderCalled`, or a VSync counter cannot satisfy the contract.

## Current execution status

The validator, schemas and failure-injection fixtures are host-executed. The production reviewer
trust list is intentionally empty until an independent human reviewer enrolls a public key through a
reviewed change. The Mac sender also still needs a release-gated pre-encode watermark mode. Therefore
no current run can claim optical presentation `PASS`; with no attached device/camera evidence the
physical gate remains `NOT_EXECUTED`, and with an untrusted or incomplete dossier it fails closed.
