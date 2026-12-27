# Superconnect productization audit — 2026-12-28

This audit records the engineering work started from public main
`7c83349b63ae4c484a544dfcd11d44a527ef6a7c`. Source implementation, native build,
automated behavior, emulator behavior, physical-device behavior and release acceptance
are separate facts. The evidence below belongs to the stated lane commit; it is not
automatically evidence for a later integrated source or rebuilt package.

## Baseline and repository history

- The latest public release at the start was `v0.3.0-preview.3`, targeting `7c83349`.
  It contains Windows x64 ZIP, Android arm64 debug APK, checksums and third-party notices.
  Its Android APK is byte-identical to preview.2 (`84d0250b0c4d6c4f2446441cabe8c79db55868f09b40daa01aebc8e0a7f0f34e`),
  as the existing release documentation states. A release target SHA does not mean
  every reused asset was rebuilt from that SHA.
- No open non-PR issues were present at the initial inspection. This is not evidence
  that the application is free of defects.
- Historical PRs [#1](https://github.com/heeh02/superconnect/pull/1) and
  [#2](https://github.com/heeh02/superconnect/pull/2) publish an earlier cropped
  Mac→Android FOSS composition. Their heads are `2033217` and `5456e97`.
  Neither is an ancestor of current main. Read-only merge simulations against
  `7871909` produce 118 and 119 conflict records. They should not replace the current
  full Core and platform graphs. Both received a source review; branches and releases
  were retained. Newer full-source gesture/input implementations require their own tests.
- [PR #3](https://github.com/heeh02/superconnect/pull/3), merged as `7871909`, repairs
  local validation and adds optional manual build recipes. No push, pull-request or
  scheduled hosted job is enabled. This work uses the authorized 5080 workstation.
- [PR #5](https://github.com/heeh02/superconnect/pull/5), merged as `f72aab7`, contains
  the shared buffer/writer, Linux lifecycle and tool fixes. [PR #6](https://github.com/heeh02/superconnect/pull/6),
  merged as `c6cf8a4`, contains Android lifecycle fixes. [PR #7](https://github.com/heeh02/superconnect/pull/7),
  merged as `1bbc3f1`, contains the Windows lifecycle and native workflow changes.
  The reviews were performed by separate agents and root integration; they are not
  represented as a human security audit or a GitHub Actions run.

## Evidence levels

| Level | Meaning |
|---|---|
| 1 | Not implemented in the relevant product composition |
| 2 | Implemented in source; current native build has not completed |
| 3 | Current native build completed |
| 4 | Relevant automated behavior checks passed |
| 5 | A stated emulator interoperability scenario passed |
| 6 | A stated physical-device interoperability scenario passed |
| 7 | All release gates for that platform/scenario passed |

Levels apply to a feature and scenario, not to an entire platform. Level 4 host
tests do not imply Level 3 native build for a different platform.

## Actual platform scope

| Platform | Source and receiver implementation | Current verification boundary |
|---|---|---|
| Windows | WGC monitor source, Media Foundation, D3D11 receiver; manual address connection, explicit pairing; Standard source is view-only | MSVC native build and automated checks; app-owned WGC window→local authenticated receiver exercised. Separate computers, monitor switching, sleep/lock and physical latency remain independent gates. |
| macOS | ScreenCaptureKit, VideoToolbox, AppKit/SwiftUI source and receiver; Bonjour and permission handling | Source reviewed. Pending-start lifecycle fixes and accessibility material changes are in draft PR #4. No current Apple-native build/run. |
| Android | MediaProjection source with foreground service and current system consent; MediaCodec receiver; touch/pen/key return when negotiated | API 35/NDK arm64 debug APK built. Host lifecycle/JNI regressions passed on their lane SHAs. Simulator and ordinary-app checks are recorded separately when completed. |
| Native HarmonyOS | ArkTS/NAPI source and receiver, public capture prompt, native video codec and XComponent display | Actual source owner exercised by host fixtures. No native ArkTS/HAP build: no installed DevEco SDK, official SDK download requires Huawei sign-in. Host fixtures are not an ArkTS compiler or device test. |
| Linux / WSL | Experimental X11 window source, FFmpeg H.264, X11 presentation, shared Rust TCP; process-local temporary trust | Native WSL/Xvfb media and lifecycle checks. This is not Windows native behavior or a Linux consumer release. |
| iPadOS | Existing UIKit/VideoToolbox receiver and gated system-picker source | Preserved; no current Apple build/device entry point. No new acceptance claim. |

macOS SwiftPM requires macOS 14. The virtual-display source uses a private Apple
interface and remains experimental; its existence is not a public-API extension-screen
release promise. Android Standard targets API 35, supports API 24+, and currently packages
arm64-v8a. Native HarmonyOS's active profiles require compatible SDK **6.1.0/API 23**,
target **6.1.1/API 24**. The old README's “API 12+” claim was incorrect and is corrected.
Android APK compatibility layers are not native HarmonyOS acceptance.

## Bug register

| ID | Priority | Finding and user impact | Change / evidence boundary |
|---|---|---|---|
| CORE-01 | P1 | A fragmented large TCP frame repeatedly reallocates/copies/zeroes the buffered prefix, increasing latency and allocator pressure | Geometric bounded growth and consumed-prefix compaction; actual baseline/candidate fixture and buffer-only benchmark |
| CORE-02 | P1 | A configured maximum smaller than a declared frame could wait indefinitely for impossible completion | Early bounded-length rejection; functional regression; wire format unchanged |
| TRANS-01 | P2 | Writer copies data before checking bounded queue admission | Admission guard precedes copying; rejected work creates no token, completion or credit; Rust + C ABI checks |
| LINUX-01 | P1 | Stalled UI fills decoded-frame events and can fail the connection with TransportWrite | Latest decoded frame replaces old pixels; real progress coalesces; superseded output is retired without claiming render |
| LINUX-02 | P1 | A terminal event arrives before codec/worker teardown finishes, allowing restart while the old worker still owns resources | Terminal state follows worker reaping; repeated real Xvfb media rounds |
| WIN-01 | P1 | WGC delegates and receiver callbacks can outlive their native owner during teardown | Weak/per-registration callback ownership, stable callback targets and ordered drain; native owned-window close/restart checks |
| WIN-02 | P2 | Fullscreen exit hit area differs from its DPI-scaled visible control; minimized receiver can be restored on frame arrival | Shared geometry and window-state fixes; native presentation checks |
| AND-01 | P1 | MediaCodec release can race a vendor call after a timed join; decoder queue bounded only by frame count | Worker owns final release; byte budget and actual completion facts; blocked-vendor fixture |
| AND-02 | P1 | Configuration/teardown can block the UI and late work can affect replacement session | Cancellable decoder installation and session/config ownership tickets; independent follow-up review and lane tests |
| AND-03 | P1 | Rotation and cancelled consent/old notification actions can target the wrong source lifecycle | Display observation, consent tombstone and per-session Stop identity; native app acceptance remains separate |
| MAC-01 | P0 risk | Stopping while ScreenCaptureKit starts may finish before the future capture is drained | Draft #4 owns pending start/stop and stream identity; deterministic Swift regressions added but not executed on Apple host. Not closed as a native-verified privacy fix. |
| HARM-01 | P1 | Late video-config/socket callbacks or role replacement can outlive their source session; process-wide native callback retains an old owner | Source identity fences, capture retirement and stable TSFN routing; host fixture only, native build blocked |
| TOOL-01 | P2 | Capability package/module invocation fails; the direct script invocation already worked | PR #3 fixes import and tests actual `python3 -m tools.check_cross_platform_capabilities` |
| TOOL-02 | P2 | Clang 14/15 omit literal visibility in AST JSON; POSIX-style word-boundary patterns miss standalone platform names in pinned ripgrep, and scanner failures could falsely report success | Compatible exact-source visibility extraction; proper boundaries and failure propagation; unchanged ABI manifests |
| DOC-01 | P2 | Harmony README SDK minimum disagrees with active build profile | Corrected API 23/24 requirements |
| DIST-01 | P1 release gate | Current workstation debug signer differs from preview.3 Android signer | No claim of in-place upgrade; preserve installed data. Matching release signing remains an external requirement. |

“P0 risk” is a source-review concern awaiting native reproduction/verification, not a claim
that an exploit or an observed unauthorized capture was reproduced. No authentication,
record protection, permission check or user-consent path was disabled for testing.

## Architecture and compatibility

The work keeps Core as the existing portable protocol/session authority and native capture,
codec, UI, storage and permission effects in their platforms. It does not create a second
protocol, change on-wire values or change the versioned C ABI. The Linux decoded-frame
retirement helper is a Rust API with no new C export. Raw compressed frames are not arbitrarily discarded:
the new latest-frame slot owns already-decoded pixels. Actual renderer/progress completion
continues to determine transport feedback.

Frame-buffer behavior is shared by Core consumers through existing secure-connection APIs.
The asynchronous C writer currently has one production consumer, Windows source transport;
Linux uses direct write-through. Windows consumer review checked borrowed-view lifetime,
caller-buffer zeroization and the writer acceptance/completion distinction. macOS, Android,
HarmonyOS and iPadOS need no new binding. Their native runtime acceptance remains platform-specific.
The [consumer adoption review](core-adoption-20261228.md) lists the actual binding paths.
The [locked Rust dependency inventory](../../release/dependencies/README.md) records 57
third-party package declarations, with its scope and remaining notice obligations.

## Fixed-commit build and regression evidence

| Candidate | 5080 result | Limit |
|---|---|---|
| Core/Linux `c8d43bd`, tree `75b5b74` | Core full 428 passed / 1 ignored; minimal 404 / 1; Transport 24; Linux native 23 and portable 15. Rustfmt/Clippy, native C/C++ transport loopback and Core ABI checks passed. | Host/FFI checks do not establish native mobile or Apple operation. Full/minimal counts overlap; do not add them as unique tests. |
| Android `678f737`, tree `8092fb8` | Clean strict Gradle build with 88 executed tasks, native Core relink, seven host CheckKt entrypoints and source/progress/presentation Rust/JNI gates passed. | Gradle `:protocol:test` has NO-SOURCE, not a passing test. Ordinary app/emulator, physical devices and signing are separate. |
| Windows `df7e3f1`, tree `c988dd8` | New MSVC Release build; 50 executed CTest cases passed, 3 opt-in labs skipped, 0 failures. Owned WGC window: 5 starts / 4 restarts, 20 frames, terminal=1, running=0, idle=1. | Current stable source path is software H.264. Test-lab capture used an owned window, not a private monitor. |

Core ABI verification covered C11/C++17 headers in 32/64-bit modes, 148 symbols and
20 unchanged variant manifests. Secure-connection functional tests passed across the
tested feature variants. The pinned Rust inventory has 834 entries. This is a test
inventory, not an additional 834 executed tests. Cross-target Core archives were built
for Linux x64, Android arm64 and OHOS arm64; an OHOS archive is not a HAP/native SDK build.

The Android APK at `678f737` has SHA-256
`56ddcc27823e5a9b502c3e8f0e7807d95cd6dfc21eba67c7f299cb480435eb67`.
Its V2 signature, 16 KiB zip alignment and native ELF LOAD alignment were inspected.
The Standard Windows executable at `df7e3f1` has SHA-256
`2a10b7aaa5266026cf194514085de9f29217509d3b4e8af2f342d0db8fe6f4b2`.
These hashes bind these particular binaries; later rebuilt development packages have
their own receipt. No private signing material was read or published.

## Interoperability acceptance scope

Each direction is independent. The required matrix is:

| Sender | Receiver | Current round's full-device acceptance |
|---|---|---|
| Windows | macOS | Blocked: no current Apple build/run entry |
| macOS | Windows | Blocked: no current Apple build/run entry |
| Windows | Android | Pending exact-candidate emulator/app run; physical-device acceptance absent |
| Android | Windows | Pending exact-candidate emulator/app run; physical-device acceptance absent |
| Windows | HarmonyOS | Blocked: native Harmony SDK/device |
| HarmonyOS | Windows | Blocked: native Harmony SDK/device |
| macOS | Android | Blocked: current Apple build/run entry |
| Android | macOS | Blocked: current Apple build/run entry |
| macOS | HarmonyOS | Blocked: Apple and native Harmony environments |
| HarmonyOS | macOS | Blocked: Apple and native Harmony environments |
| Android | HarmonyOS | Blocked: native Harmony SDK/device |
| HarmonyOS | Android | Blocked: native Harmony SDK/device |

The required per-direction checklist is discovery, first pairing, trusted reconnect,
video/configuration, supported input, revocation, clean disconnect, interrupted connection,
sender restart, receiver restart, network change and mixed-version behavior. A media-only
lab run may fill only its explicitly observed columns. Windows→Windows localhost and
Xvfb→Xvfb are useful implementation tests, not substitutes for this matrix.

Two additional same-workstation directions have actual media evidence:

| Sender → receiver | Observed result | Boundary |
|---|---|---|
| Windows `31a6e42` → WSL `c8d43bd` | Owned 640×360 WGC window, explicit pairing, authenticated TCP. Sender feedback reached 450 render calls; Linux recorded 451 consecutive render-call IDs and 62/62 distinct drawable samples. | Windows loopback forwarding into WSL; different sample cutoffs explain different counters. Windows stopped idle; Linux reported TCP EOF, not a claimed graceful remote-stop signal. |
| WSL `c8d43bd` → Windows `31a6e42` | Owned 960×572 X11 window, explicit exact-peer approval. Receiver complete=719, submitted/output/RenderCalled=713, one recovery and one keyframe request. Explicit source stop, Windows disconnect and Linux worker drain completed. | Single-use local byte relay between WSL and Windows loopback because of NAT. Requested 30 fps does not establish sustained 30 fps or zero loss. |

See [bidirectional laboratory evidence](windows-wsl-20261228.md) for the executable
hashes, commands, consent actions, clock definitions and raw-record references.

## Measurement rules and current infrastructure

The 5080 workstation provides Windows with MSVC 19.44 and Windows SDK 10.0.26100,
plus WSL Ubuntu 22.04 and pinned Rust 1.97.1. Dependencies are installed in project-specific
locations. Android uses JDK 17, Gradle 8.9, SDK 35 and NDK 27.2.12479018. macOS native
compilation and native HarmonyOS SDK/signing are external blockers. Paid hosted CI is not used.

For every media run, preserve source tree/commit, package/binary hashes, actual installed
identity, OS/device, codec, dimensions, network, duration and the exact measurement method.
Capture-to-render-feedback time includes the return path and is not physical end-to-end
scan-out latency. A GPU engine sample or zero-copy flag alone does not prove hardware
encoding. Report skipped tests separately from passed tests. Soak evidence belongs to the
binary that ran; later code changes require their own run.

The Core buffer benchmark uses one 1,048,576-byte payload plus a six-byte header, delivered
in 1,024-byte chunks. Across seven samples on a shared 5080 WSL host, baseline `7c83349`
grew storage 1,021 times with median 197,208 µs; candidate `2794f35` grew it 9 times with
median 2,154 µs. This measures push, peek, byte comparison and consume for a single buffer.
It does not measure codecs, network or application latency and is not a new FPS/default claim.
The candidate `2794f350f25533266b96528943a2a5513eda1fde` was a local development-lane
commit. Its `core/src/wire/frame.rs` blob matches public `f72aab7` exactly:
`f25d9fc995bde5f0e0a88c742c8e9243c5035ee4`.

## Release and upgrade boundary

The latest published release remains a preview. Native build success does not establish
release readiness. Windows Authenticode, macOS Developer ID/notarization, matching Android
release signing and native HarmonyOS signing/device acceptance remain independent gates.

Android preview.3 certificate SHA-256:
`80f866d2614df189d01433c2d2229d3e1f4db158e7319d1e2b28784ff5ea623c`.
Current isolated workstation debug certificate SHA-256:
`763dd8404c8721bf9f9879d3a3bc60f72548545cc4b7af598ff3513aae6e6ab1`.
The package name is the same and no signing-rotation chain is present. An existing installation
cannot be silently upgraded with the new debug APK. Do not uninstall it automatically or
discard user data to make a test pass. New packages must be labelled development/preview.
