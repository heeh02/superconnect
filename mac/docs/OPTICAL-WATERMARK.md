# Mac pre-encode optical watermark boundary

This component exists only to support an explicitly configured physical presentation-evidence run.
It is not a product feature, protocol capability, entitlement or store tier. Ordinary `Producer`
initializers pass no `OpticalWatermarkSessionConfiguration`, so the stage returns `disabled` and the
captured bytes are unchanged.

## Proven path

`ScreenCapture` asks ScreenCaptureKit for IOSurface-backed `420f` (NV12) in SDR mode and `x420` with
PQ in HDR mode. `Producer.submit` runs `OpticalWatermarkPreEncodeStage` before it constructs or calls
the encoder. In evidence mode the stage writes the luma and neutral chroma of the same `CVPixelBuffer`
that `VideoEncoder` passes as `imageBuffer` to `VTCompressionSessionEncodeFrame`; it does not use a
SwiftUI, AppKit or receiver overlay.

The 56 by 40 module grid contains three finder marks and a fixed 64-byte payload:

- `SCWM`, version and fixed payload length;
- `sessionIdSha256` (32 bytes);
- nonzero evidence generation;
- nonzero, strictly increasing `sourceFrameId`;
- nonzero, strictly increasing sender monotonic microseconds;
- CRC32 over all preceding bytes.

Each payload bit is written three times in separated grid positions. The in-process pixel observer
majority-decodes the copies and validates the CRC. A strict test additionally passes the watermarked
buffer through real H.264 VideoToolbox encode and decode and recovers the same payload from decoded
pixels.

## Fail-closed surface

Only mutable, IOSurface-backed, two-plane `420f` buffers large enough for four pixels per module are
accepted. Evidence mode rejects `x420`/PQ, `420v`, BGRA/non-planar buffers, non-IOSurface buffers,
invalid dimensions, write-lock failure, zero or regressed frame/time identity, synthetic heartbeat
reuse and stale owner generations before an unwatermarked frame can reach the encoder. Stop clears
the stage state. The typed configuration is single-use, so restarting the same Producer cannot reuse
the same session/generation identity; a late callback from the stopped generation is ignored before
pixel mutation.

## One-time formal QA launch

There is deliberately no GUI switch. Ordinary launches do not read a config file and continue to
construct every Producer with evidence disabled. A QA run must invoke the exact executable with the
exact reserved argument:

```sh
/Applications/Superconnect.app/Contents/MacOS/superconnect \
  --superconnect-optical-evidence-config-v1 /absolute/private/session.json
```

Create the config reproducibly from the exact formal app. The peer-identity file contains the exact
authenticated peer ID and must itself be same-owner mode `0600`:

```sh
install -d -m 700 /absolute/private
python3 tools/mac_optical_evidence_config.py \
  --app /Applications/Superconnect.app \
  --output /absolute/private/session.json \
  --session-id-sha256 <64-lowercase-hex> \
  --receiver-generation <harmony-receiver-generation> \
  --peer-identity-file /absolute/private/peer-id.txt \
  --host-generation 2 \
  --valid-for-seconds 300
```

The generator is a reproducibility aid, not a trust root: formal artifact signing is still verified
by the release gates, and the running app independently hashes its own executable and checks its
embedded source/bundle identity before consuming the contract.

Generation `2` is the normal first Session generation through the product recovery path
(`beginConnection` reserves 1; the first recovered open reserves 2). It remains explicit because a
legacy/direct test path may instead use 1; a mismatch is terminal.

The strict flat JSON binds its contract, source SHA, bundle ID, executable SHA-256, session hash,
receiver/watermark generation, domain-separated expected peer-identity hash, expected HostConnection
generation and expiry. The validity window is at most ten minutes. The loader walks the absolute path
with retained `openat` directory descriptors and `O_NOFOLLOW`, requires a same-owner `0700` final
parent and one-link regular `0600` config, rejects duplicate/unknown/missing keys, then creates an
adjacent `O_EXCL` consume receipt. The receipt is file- and parent-fsynced and contains only a
domain-separated semantic binding hash, claim time and this explicit classification:

`CONSUMED_NOT_HANDSHAKED_NOT_PRESENTATION_EVIDENCE`

It is a replay/crash poison, never a handshake or presentation receipt. A crash, second process,
second device or second claim cannot reuse it.

Only `HostSessionRuntime.onConnected` may authorize the shared lease, after authenticated records,
peer hash, expected HostConnection generation and expiry all match. The first Router claim yields one
typed `OpticalWatermarkSessionConfiguration`. Retry/recovery, caps reconfigure, UDP downgrade, wake,
projection restart, capture/encoder/watermark fatal and a second Producer claim terminate the QA
session; none may rebuild a normal unwatermarked Producer.

## Remaining physical evidence blocker

There is still no independent-camera video, attached-device observation or trusted reviewer result in
the repository. These host tests prove the formal launch and pre-encode seam, but **do not prove
Harmony panel presentation** and cannot make an optical evidence dossier PASS.

Run the component gate with:

```sh
bash tools/check-mac-optical-watermark.sh
```
