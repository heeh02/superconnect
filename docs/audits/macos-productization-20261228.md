# macOS productization review — 2026-12-28

## Acceptance status

This change is a **source-reviewed draft**. No macOS executable, native XCTest result, screenshot,
physical-device result, Developer ID signature or notarization is claimed. The authorized 5080lp
workstation runs Windows and WSL; the known Mac did not provide a reachable SSH build entry point.
The maintainer requested workstation execution and no paid GitHub-hosted Actions.

## Reviewed implementation

| Area | Existing implementation | Review result |
| --- | --- | --- |
| Source | ScreenCaptureKit display capture; VideoToolbox hardware H.264/HEVC | A pending asynchronous start was not part of the stop completion barrier. Fixed in this draft. |
| Receiver | Native authenticated listener, VideoToolbox decode and AppKit display | Present in the Standard composition. Runtime and cross-device acceptance remain unverified here. |
| Permissions | Explicit screen-recording guidance; Accessibility is scoped to permitted remote control | Receiver workspace remains usable without capture permission. No permission bypass introduced. |
| Virtual displays | Private `CGVirtualDisplay*` adapter | Experimental; this review provides no public-API or distribution compatibility claim. |
| Lifecycle | Rust source-lifecycle policy with Swift native effects | Stop/cancel now fences callbacks before awaiting OS completion. Wire and C ABI are unchanged. |
| UI | Shared generated theme, source/receiver workspaces, inline onboarding | Navigation uses native material with opaque accessibility fallback. Onboarding observes Reduce Motion. Video surfaces are unchanged. |
| Manual devices | Typed address persisted in UserDefaults, then passed to the existing TCP path | The draft now validates host/port and preserves scoped IPv6 when grouping devices. Invalid text stays editable. |
| Build/distribution | Swift package, canonical Rust static archive, universal app script | Apple Silicon/Intel and ad-hoc/signed paths exist. Native build and signing remain external gates. |

## Lifecycle changes

`Producer` records the task that starts the capture driver. A stop first invalidates the active
generation on the encode owner queue, disconnects callbacks, cancels the heartbeat and removes
pending work. One shared stop task then waits for the OS start, stops capture, drains the encoder
and publishes the stopped state. Concurrent stop callers await that same completion.

A failed or cancelled start cleans up only its own generation. An old continuation cannot clear
the callbacks of a later session. Cancellation also initiates callback fencing while the OS start
is still pending. The completion barrier intentionally does not report capture stopped before the
OS operation has drained; the UI must keep its stopping state during that interval.

`ScreenCapture` registers the stream identity before its first possible output, removes the stream
output during teardown, and snapshots each callback together with the corresponding stream identity.
Queued output from an earlier `SCStream` cannot borrow a newly installed callback after restart.

The existing Rust lifecycle remains the authority. No platform protocol, encryption operation,
pairing rule, control permission, timestamp format or ABI is changed.

## Verification performed

- Independent source review checked lifecycle ordering, cancellation, shared stop ownership,
  callback-lock ordering and the proposed regressions. Two review findings were addressed:
  cancellation covers the final owner-queue barrier, and unexpected captured frames fail the test
  normally instead of exhausting an empty fake-encoder list.
- `bash tools/check-mac-dashboard-navigation.sh`: passed.
- `python3 tools/check-mac-wire-source-closure.py --codec-only`: passed.
- `python3 tools/tests/test_mac_wire_source_closure_modes.py`: **6 tests passed**.
- `bash tools/check-mac-optical-watermark.sh`: its 3 Python tests passed, then the native stage stopped
  because the canonical Apple Core archive is unavailable. The complete gate did **not** pass.
- `git diff --check`: passed.

The production source seal was regenerated with `tools/mac_production_source_seal.py` after the
source review. This binds the reviewed bytes; it is not a native execution receipt.

## Manual address and IPv6 follow-up

The earlier view model split the last decimal component of a bare IPv6 address into a port and
accepted port zero. `ManualWirelessEndpoint` now validates numeric literals with Darwin
`inet_pton`, accepts ordinary hostnames, keeps the default port 8888, and requires `[IPv6]:port`
for an explicit IPv6 port. Invalid input does not mutate or publish the device list. The UI
retains that input and explains how to correct it. Adding an address neither connects nor pairs.

Existing bracketed hosts normalize when read from UserDefaults; malformed stored entries are
excluded without rewriting the stored data during the read. An address already mis-split by the
old application cannot be reconstructed reliably and may need re-entry. Existing IPv4/hostname
IDs retain their format. DeviceStore now keeps the interface scope in endpoint keys, so
`fe80::1%en0` and `fe80::1%en1` are not merged merely because their address literals match.
The existing shared peer-key grouping across interfaces remains unchanged.

The source-only follow-up was reviewed at local commits `974af50387c0a431399c988dfdc663dbd10145e3`
and `9516c2a16b4f2da428933d3942591f49b5e14c82`. Dashboard, Bluetooth opt-in, module-size and all ten
static inventory checks passed. A tree-sitter syntax check found no parse errors in the seven
changed Swift files; it is not Swift type checking. The actual `mac/test-core-active.sh` entry
exited 69 with `apple_toolchain_missing_xctest`. Five manual-entry/discovery tests and two scoped
DeviceStore tests are added but unexecuted. Native XCTest discovery must regenerate the
`mac-swift` inventory on the Apple host; no test-list output was fabricated here.

## Reliable sender admission follow-up

The same CONTROL record type can originate on the lifecycle, encode and receive queues.
Previously, framing and insertion into the TCP queue were separate operations. Recovery also
framed its anchor before the asynchronous GOP callback, then sent a newer video-epoch CONTROL
before that older anchor. The reviewed change keeps the existing per-session recursive driver
owner through framing and synchronous transport admission. It adds no global lock and holds no
driver lock while awaiting native transport completion.

Recovery now retains typed identity while the GOP operation is pending. After checking the
connection generation, producer, stream epoch and current recovery identity, it creates
`video_epoch`, `recovery_anchor` and the keyframe as one logical transport message. A retired
Session writer fails explicitly; it cannot switch to unprotected fixture framing. An inline
transport completion is delivered once, after leaving the admission owner.

The source change is frozen at local `af844adf5dac75bda5fb869cf88fb520b2a99f3b`, production tree
`75b04d35e43b9d204d645c317bc1a92ba9837dc7`, with reviewed source seal
`b966a2dc200e2dab45903a01c200d705b984d4790cd6a950696130c6499a7329`.
Independent review also traced the ordinary native responder: its ready-state business controls
already execute on one owner queue, so it does not receive an additional lock.

Ten changed Swift files passed syntax parsing; codec source closure, six source-authority
functions, Dashboard/Bluetooth/module-size and the ten static inventories passed. These are
source checks, not Swift type checking. Five Session admission tests and one retired-writer
test are added, and two existing recovery tests are updated. The four selected test classes
contain 28 source tests; **none ran on Apple XCTest**. The actual native test entry exited 69
with `apple_toolchain_missing_xctest`. Regenerate `mac-swift.txt` from real Apple test discovery
and run the selected tests before merging this draft.

## Native regression and device gate still required

`ProducerLifecycleTests` retains the existing three callback/drain/restart regressions and adds:

1. Stop during a suspended capture start waits for teardown before restart.
2. Callbacks remain inert while OS stop is suspended.
3. Failed capture start drains resources and permits restart.
4. Cancelling a suspended start promptly fences callbacks and drains the pending OS operation.

These **seven Swift tests are added/preserved, not executed in this environment**. On an authorized
Mac with Xcode and pinned Rust, from a clean candidate checkout:

```sh
set -e
archive="$(bash tools/build-mac-core-ffi.sh --host)"
export SC_MAC_CORE_FFI_LIBRARY_PATH="$archive"
tools/with-apple-toolchain.sh xcrun swift build --package-path mac --product superconnect-app-standard -j 2
bash mac/test-core-active.sh -j 2 --filter 'SuperconnectCoreTests|SuperconnectMacPlatformTests|SuperconnectAppTests|ProducerLifecycleTests'
tools/with-apple-toolchain.sh xcrun swift test --package-path mac --disable-sandbox list
```

Then test actual ScreenCaptureKit start/cancel/stop, repeated reconnects, screen-recording consent,
receiver approval/revocation, sleep/wake, display changes, Retina scaling, minimum window sizes,
light/dark/high-contrast appearance, Reduce Transparency and Reduce Motion. Use a dedicated
non-private test window or desktop. Record the exact installed app identity, macOS/Xcode versions,
source commit, codec, dimensions, network and measurement method. Cross-platform directions must
be accepted independently, with a visible stop path on both devices.

Also check manual entry, invalid-port feedback, IPv6 scope, removal and persistence in a controlled
app profile. Confirm that adding an address sends no connection or trust request. The seven
manual-address/DeviceStore regressions are separate from the seven producer-lifecycle tests.
