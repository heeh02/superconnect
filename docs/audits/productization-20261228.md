# Superconnect productization audit — 2026-12-28

This audit records the engineering work started from public main
`7c83349b63ae4c484a544dfcd11d44a527ef6a7c`. Source implementation, native build,
automated behavior, emulator behavior, physical-device behavior and release acceptance
are separate facts. The evidence below belongs to the stated lane commit; it is not
automatically evidence for a later integrated source or rebuilt package.

## Current engineering checkpoint

The Windows hardware path is integrated through [PR #11](https://github.com/heeh02/superconnect/pull/11),
merge `6b06cd6d5fdfebfaf7cd883bbe2a1fbad141a79c`. Its tree is exactly the tested
`42ada341423955b17e754aa4cc10eb5a599714c0`. The subsequent lifecycle/ordering, DNS,
global Stop, trust reset and Android changes have separate fixed-commit receipts below.
The two-hour Windows runs are still in progress at this checkpoint; they are not recorded as passes.

Android emulator work has now exercised ordinary app pairing, receiving, the system's
MediaProjection prompt and a foreground source service. It exposed two further real failures:
concurrent record admission and a watchdog that terminated a legitimately static display.
The ordering changes passed native Rust/JNI regressions and a receiving scenario. The static
display change passed host regressions and a deliberate static-screen emulator rerun. Cold codec
creation separately exceeded the old two-second preparation budget; a bounded initial-only
budget and same-worker cancellation fix passed eight host regression entrypoints; its cold emulator
rerun remains pending. None of these results
is a physical Android-device acceptance.

Windows trust-reset dialogs, actual disposable DPAPI records and the ordinary Settings page
have been tested separately. No real user trust records were cleared during this work. macOS
and native HarmonyOS remain blocked at their platform-native toolchain/device boundaries.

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
| Windows | WGC monitor source, NVIDIA/other compatible asynchronous Media Foundation hardware encoder with software fallback, D3D11 receiver; explicit pairing; Standard source is view-only. Global Stop and trust-reset Settings are tested development changes. | MSVC native build and automated checks; app-owned WGC window→local authenticated receiver exercised. DNS-SD discovery and system window-picker work have separate gates. Separate computers, physical monitor switching, sleep/lock and scan-out latency remain unaccepted. |
| macOS | ScreenCaptureKit, VideoToolbox, AppKit/SwiftUI source and receiver; Bonjour and permission handling | Source reviewed. Pending-start lifecycle fixes and accessibility material changes are in draft PR #4. No current Apple-native build/run. |
| Android | MediaProjection source with foreground service and current system consent; MediaCodec receiver; touch/pen/key return when negotiated | API 35/NDK arm64 debug APK built. Real Rust/JNI ordering and lifecycle regressions passed. Both Windows directions reached decode/render-call stages in the emulator; a static-screen rerun resumed and stopped cleanly. ATD screenshots are black; visible output and physical-device acceptance are absent. |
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
| WIN-03 | P2 | Source always selects the software encoder despite a compatible capture-adapter hardware MFT; capture/wake scheduling loses updates in the tested workload | PR #11, native NVIDIA path, five hardware/fallback/IDR/drain checks and owned-window capture. Short shared-host measurements are not a universal speedup. |
| WIN-04 | P1 | Receiver EOF can leave an old decoder/output owner alive across replacement | PR #12 retires the matching generation and drains the decoder; actual MF regression renders zero old frames and 30 replacement frames, with eight reconnects. Two-hour acceptance is pending. |
| WIN-05 | P1 | Receiver response sealing and queue insertion can occur in different concurrent orders; borrowed FFI connection views need operation lifetime protection | PR #12 binds sealing to FIFO admission and serializes connection operations; native regression and real media tests. Existing authentication and record format remain. |
| WIN-06 | P1 | A valid hostname can reach a source path that only supports numeric connection addresses | PR #15 adds cancellable native DNS resolution under the connection deadline; real literals and controlled DNS callback/Stop/deadline cases pass. Full combined Standard build remains separate. |
| WIN-07 | P1 | Changing pages hides Stop; an old role confirmation can survive session replacement | PR #14 keeps Stop on every page and fences modal decisions. Real window procedure/Rust reducer tests cover eight stale-Yes cases and cancellable current handoff. |
| WIN-08 | P1 | Application has no visible local trust revocation action | PR #17 adds Settings → Clear pairing and quit, complete teardown before record removal, No-default confirmation and partial-failure reporting. Disposable real DPAPI store tests and 17 native dialog cases pass. |
| WIN-09 | P2 | Listener-only retry is mistaken for an interrupted peer session | PR #14 requires a nonzero peer generation; native baseline/candidate test confirms correct copy, disabled Stop and no role dialog. |
| WIN-10 | P2 | Windows Source has no nearby receiver chooser | Candidate `e390663` adds bounded cancellable native DNS-SD browsing and a modeless chooser that only fills the address. Real popup keyboard/selection and controlled callbacks passed. A temporary self-registration did not resolve its address; cross-device discovery is still unaccepted. Windows Receiver advertisement is not added. |
| WIN-11 | P1 | A Stop queued behind blocked startup or media work can allow further capture/encode/video effects before cancellation is processed | Three native controlled-effects baseline repetitions reproduced all four cases. Candidate `7be6fa6` closes admission at Stop, prioritizes owner drain and covers queued Share, capacity and Shutdown. Final fixed-candidate native regression is pending. No real desktop or network output was used in this reproduction. |
| AND-01 | P1 | MediaCodec release can race a vendor call after a timed join; decoder queue bounded only by frame count | Worker owns final release; byte budget and actual completion facts; blocked-vendor fixture |
| AND-02 | P1 | Configuration/teardown can block the UI and late work can affect replacement session | Cancellable decoder installation and session/config ownership tickets; independent follow-up review and lane tests |
| AND-03 | P1 | Rotation and cancelled consent/old notification actions can target the wrong source lifecycle | Display observation, consent tombstone and per-session Stop identity; native app acceptance remains separate |
| AND-04 | P1 | Receiver progress and Source recovery/control writes can seal in a different order from actual TCP writes | PR #16 serializes receiver seal/admission and Source framing at the write boundary. Real JNI concurrency regressions pass; Windows→Android normal pairing and media rerun completes without the earlier rejection. |
| AND-05 | P1 | Surface-input encoder legitimately emits no frames for an unchanged screen, but watchdog ends sharing after grace | Reproduced with ordinary MediaProjection permission and foreground service. Candidate `cd89329` distinguishes a returning drain worker with a conserved, unchanged, empty application ledger; eight host groups pass. Emulator static gap 71.203 seconds then resumed and stopped, with 19 render calls and no recovery. A silently discarding codec is still not distinguishable from no Surface input. |
| AND-06 | P1 | First codec-service creation can exceed the two-second preparation deadline before an otherwise valid source begins | A cold emulator create call took about 6.88 seconds. Reviewed `1fed359` gives preparation without an active codec ten seconds; live replacements, activation and retirement retain two-second budgets. Cancellation is checked between physical calls, and the worker retains resource cleanup. Eight host entrypoints passed; cold emulator rerun remains pending. |
| MAC-01 | P0 risk | Stopping while ScreenCaptureKit starts may finish before the future capture is drained | Draft #4 owns pending start/stop and stream identity; deterministic Swift regressions added but not executed on Apple host. Not closed as a native-verified privacy fix. |
| MAC-02 | P1 | Ordinary controls can frame and enqueue in different concurrent orders; recovery frames an anchor before an async callback but sends a newer control first | Draft #4 uses the existing Session owner through synchronous admission and creates the recovery batch only after identity checks. Source review/static checks passed; six new Swift regressions remain unrun without Apple XCTest. |
| HARM-01 | P1 | Late video-config/socket callbacks or role replacement can outlive their source session; process-wide native callback retains an old owner | Source identity fences, capture retirement and stable TSFN routing; host fixture only, native build blocked |
| TOOL-01 | P2 | Capability package/module invocation fails; the direct script invocation already worked | PR #3 fixes import and tests actual `python3 -m tools.check_cross_platform_capabilities` |
| TOOL-02 | P2 | Clang 14/15 omit literal visibility in AST JSON; POSIX-style word-boundary patterns miss standalone platform names in pinned ripgrep, and scanner failures could falsely report success | Compatible exact-source visibility extraction; proper boundaries and failure propagation; unchanged ABI manifests |
| TOOL-03 | P2 | CMake's default ASCII string extraction splits Chinese source and falsely reports 529 lines for a 470-line UI module | PR #17 explicitly reads UTF-8; native mixed-Chinese/blank-line 500/501 boundaries and both presentation gates pass. The size limit stays 500. |
| TOOL-04 | P2 | The portable production source contract still pins the pre-reset peer-store sources | Independently re-reviewed the KnownFolder/nonrecursive reset addition and regenerated only its two source seals; all other 13 remain unchanged. The exact frame/input/video source-contract command passes. The gate is registered in the non-Windows CTest graph. |
| DOC-01 | P2 | Harmony README SDK minimum disagrees with active build profile | Corrected API 23/24 requirements |
| DIST-01 | P1 release gate | Current workstation debug signer differs from preview.3 Android signer | Opt-in Standard Preview uses a separate application ID and data directory. This permits side-by-side development installation; it does not restore Standard's upgrade signing chain. Matching release signing remains external. |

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
| Windows `df7e3f1`, tree `c988dd8` | New MSVC Release build; 50 executed CTest cases passed, 3 opt-in labs skipped, 0 failures. Owned WGC window: 5 starts / 4 restarts, 20 frames, terminal=1, running=0, idle=1. | That baseline's source path is software H.264. Test-lab capture used an owned window, not a private monitor. |
| Windows PR #11 `e19adf0`, tree `42ada34` | Exact public native build, 50 executed CTest cases passed / 3 opt-in skips; hardware, forced IDR, fallback, drain and Stop trials passed. | Native NVIDIA path on this workstation. Device switch fixture is not physical GPU removal. |
| Windows PR #12 `9839c48`, tree `1fa2df2` | Exact public native build, 50 CTest cases passed / 4 explicit opt-in skips; Source/Receiver cases repeated 12 times; actual MF EOF/reconnect, five hardware cases and owned WGC restart passed. | The additional skip is visible, not counted as a pass. Two-hour runs bind to this binary set, not future combined builds. |
| Windows PR #17 `f9eb94c` production / `9c58b70` test-only update | Standard, Home and Core targets built; 2/2 native Store/Home tests passed. UTF-8 boundary and both source fixtures passed. Real app page navigation, keyboard traversal, 144-DPI resize and exit passed. | Only two gate scripts plus inventory changed after the build. No user store reset; screenshots cover the app's own safe pages. |
| Windows DNS `4da164f` / PR #15 `27284e8` | Native source-transport target and 12 repetitions of relevant transport/reconnect tests passed. | This receipt is for the transport target, not the complete Standard executable. |
| Windows discovery `e390663`, tree `3ca9f64` | Job `20261228-071951-sc-dns-n3-0c2ed5` exited 0: actual HWND chooser, keyboard traversal/Enter/Escape, controlled WinDNS callbacks, cancellation, catalog and Home checks passed. | Reused unchanged native libraries; final combined Standard build is separate. Opt-in own-service address resolution did not pass and is not counted as successful discovery. |
| Android PR #16 `cbed7c8`, tree `9257916` | Both ordering fixes integrated. Source real JNI regression passed seven groups; receiver real JNI concurrent progress/admission checks passed. Diagnostic x86 APK retained identical application/Core sources. | Diagnostic ABI is additional test packaging. Final arm64 package must be rebuilt after the static-display fix. |
| Android cold preparation `1fed359` | 5080 job `20261228-072714-sc-mob-cold-host1-2112eb` exited 0; eight Kotlin host entrypoints, including blocked-stage cancellation, same-worker cleanup and unchanged live-session deadlines, passed. | Reuses the checksum-verified unchanged JNI. This is not a cold emulator rerun or a final APK build. |
| Harmony PR #8 `c9d3b5a`, tree `2176e7c` | 44 host commands completed; three required native-SDK gates exited 73. OHOS Rust archive built. | The 73 exits are blockers, not passing tests; no ArkTS/HAP compilation or native HarmonyOS run. |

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
| Windows | Android | Ordinary pairing and emulator decode/render-call scenario passed on the stated diagnostic APK. Visible screenshot and physical-device acceptance absent. |
| Android | Windows | Ordinary pairing, system MediaProjection permission and foreground service; static-display fix rerun reached 19 render calls, resumed after 71.203 seconds without output, then user Stop completed. ATD visible output and physical-device acceptance absent. |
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

### Android emulator evidence

The Windows host has no enabled WHPX accelerator. WSL `/dev/kvm` is unavailable to this
session. System security/virtualization settings were left intact. Google API images with
ARM translation booted but suffered SystemUI/GMS ANRs or ADB failures. The isolated Google
ATD API 30 x86_64 image subsequently booted with one virtual CPU and 1536 MiB of memory.
Its hardware-rendering limitations make the observed black screenshots unsuitable as visual
acceptance. UIAutomator text, real system permission actions, foreground-service facts and
decoder/capture/transport logs are retained separately.

Windows→Android job `20261228-062728-sc-win-andtx3-364ae9` used the receiver ordering fix
diagnostic APK (SHA-256 `8c073413b9b086f721bf33ef6dc59d593465b963772e24f4ae4606079444828f`).
In 20.010 seconds, Android reported 304 complete frames, 125 submitted/output frames and
123 render calls. Windows reported 355 WGC captures, 319 accepted video frames and 325/325
writer completions, peak pending one, zero writer failures. Nine matched return-feedback
observations had P50/P95/P99 7303/10571/10571 ms. This is poor emulator responsiveness,
not evidence that the product has reached a low-latency target.

The exact combined ordering source `cbed7c8` was also built as diagnostic `362be038`, APK
SHA-256 `804f8df5c0c6944d51690723edb469d4e02498bf7f30c8b0f1c7550c07b0aaee`.
Android→Windows used normal app approval and the system capture dialog, not injected permission.
Windows received 480×854 configuration and two render calls before the static-display watchdog
ended the session. Fewer than ten media frames fails the existing receiver laboratory criterion.
That failed run remains recorded; it is not overwritten by a later fix.

The static-screen rerun used `b0cff7fd2d213b51dae4583ff717db3f4a008629`, with application/Core
sources identical to `cd89329` and diagnostic x86 packaging. APK SHA-256:
`f95b32acc29138e301d9472f90854f93f80929694f1c2a60e1805a487f2c8871`.
The normal system projection prompt and foreground service were exercised. Windows received
480×854 H.264, with complete/submitted/output/RenderCalled all 19; recovery, reset, anchor and
keyframe-request counts stayed zero. The 86.765-second render span includes a deliberate
71.203-second static gap; that gap is not a latency or jitter measurement. After an own-app
scroll, fresh video resumed. Explicit Stop ended the session with normal disconnect and exit 0;
the later Android check found neither active projection nor foreground service.

An earlier cold run of the same APK authenticated and received configuration but produced zero
media, exiting 1. Its codec creation blocked for approximately 6.88 seconds. That independent
failure remains recorded separately from the successful warm static-screen run. The preparation
budget patch does not forcibly interrupt a vendor call already in progress.

Harmony's existing ordinary CONTROL ordering was also checked without changing production code.
Fifteen host scenarios executed the actual ETS queue/sender/socket-owner modules against in-memory
socket callbacks and placeholder ordering tokens. Controls stayed ordered, recovery anchors stayed
adjacent to their IDR, retired owners wrote nothing, and anchor failure prevented IDR submission.
This is functional scheduling evidence, not native encryption, HAP or device execution.

## Performance and long-run evidence

All measurements below are from the shared RTX 5080 Laptop workstation, Windows native
MSVC/Media Foundation and local authenticated TCP. The source is a purpose-built animated
window containing no private desktop content. `RenderCalled` means the receiver invoked its
render path. `Presented` remains zero because physical presentation completion was not observed.

| Run | Workload | Observed result | Acceptance boundary |
|---|---|---|---|
| Earlier software 30-minute soak `20261228-044552-sc-win-soak30a-ed8748` | `7debc635`, 640×360, approximately 15 Hz animation, software H.264, local TCP | 1803.432 s; complete 26766, submitted/output/render-called 26733; four recoveries/four IDR requests; clean processes and ports at exit | Passed that fixed binary and scenario. Invalid old mixed-clock age/latency fields are excluded. |
| Earlier attempted software two-hour soak `20261228-051628-sc-win-soak2h-13c8d7` | Earlier PR #7 binary, same 640×360 software path | Last progress 1435.341 s; job failed after 1471.88 s with a broad staged-ingress error | Failed. Shared memory pressure was observed but is not a proven cause. Later Android's more specific error is not assumed to have the same cause. |
| PR #12 short hardware run `20261228-061005-sc-win-ordhw-e76a46` | `9839c48`, NVIDIA H.264, 1920×1080, 25.187 s | 1358 render calls, 53.877/s, max inter-render gap 65.415 ms, writer 1364/1364, peak pending one, zero failure | 26 matched capture-to-feedback observations: P50/P95/P99 8/23/341 ms. Return feedback is not optical scan-out latency. |
| PR #12 hardware two-hour run `20261228-061102-sc-win-ordhw2h-4214c5` | Same fixed candidate, 1920×1080 native NVIDIA path | In progress | Do not count as passed until final completion, cleanup and resource receipt. |
| PR #12 software two-hour run `20261228-061625-sc-win-ordsw2h-9497fe` | Same fixed candidate, 640×360 / 50 ms animation, software H.264 | In progress | Separate software fallback coverage; do not add its frames to the hardware result. |

For the earlier successful 30-minute run, from the 120-second warm interval to the
1800-second sample, Source private bytes rose 89.996→93.859 MiB, Receiver 121.945→122.934 MiB.
Handles/threads fell 561→548 / 45→41 and 582→574 / 45→43 respectively. Mean process CPU was
6.343898% and 3.945289% of one logical core. These sampled observations do not prove the absence
of every leak. The raw CSV and a reproducible resource plot are retained in the evidence bundle.

An additional output-rate adaptation experiment `ae9d3ee` was **not adopted**. Same-emulator
A/B/B/A runs had median feedback render-call rates 13.384/13.842/13.969/13.290 per second and
some lower queue/latency samples, but one modified P99 was worse and host load varied strongly.
A deterministic short-overload model also increased P95 wait 1524→1634 ms and completed fewer
frames, despite a lower peak queue. That model is not measured product performance. The evidence
does not justify changing the default pacing policy; the patch and unsuccessful comparison remain
available for further work.

## Native GUI and consent checks

Windows now has actual screenshots of home, send, help and Settings at 144 DPI, with 1440×1020
and 1080×780 client sizes. Page switches, Enter, Tab/ShiftTab, real resize and process exit were
exercised. The product enforces its 720×520 logical minimum; requesting a 400-high ordinary
window did not produce an extra accepted layout. A separate native control fixture covers short
work-area placements at 400/420/440/520 logical heights.

The Windows theme follows native light/dark/high-contrast state, with DWM material on supported
system framing. These screenshots are light-mode evidence, not proof of every theme or a full
client-area Gaussian blur. The video path has no newly added CPU blur pass. macOS material and
Reduce Motion changes remain source-only. Native HarmonyOS screenshots and a visually accepted
Android emulator screenshot are not available at this checkpoint.

The independent role harness exercised actual MessageBoxW and the real Rust presentation
reducer, while rejecting any media or listener start. Eight stale-Yes cases produced no share.
The trust-reset harness exercised seventeen dialogs: sixteen negative/stale outcomes performed
no store operation; current Yes invoked one fake store reset only after complete teardown. The
real DPAPI/file-deletion regressions ran separately in fresh GUID directories. This separation
tests both functionality and ordering without clearing the user's actual pairings.

## Final candidate review follow-up

The first combined candidate `4b53ad5`, tree `1f6d156`, passed independent source-boundary
review. Core, transport, Linux, protocol and unchanged platform source trees matched their
reviewed ancestors. A subsequent Windows Stop review found a reachable admission window.
The native baseline probe (`20261228-074553-sc-win-stopb2-dc1bac`, executable SHA-256
`270df0f71d2532fe18b58870a4db1f16c69d2a21347981450e1ff9c08d100f9d`) repeated three times:
blocked encoder startup followed by Stop/Shutdown still produced one capture/Ready effect;
queued raw frame 8 crossed Stop into an encoder submission; queued encoded output crossed
Stop into one fake video/write. Each native probe exited 1 as expected. The wrapper exited 0
only because it verified those baseline failures. The fixture never opens a real network or
capture target.

Reviewed `7be6fa6` uses a dedicated Stop/Shutdown intent, prevents new admission immediately,
retires queued work, and lets the original worker drain already-owned native effects. Successful
driver startup is recorded before the cancellation check. Native calls already in progress are
not forcibly interrupted. Eight controlled scenarios include queued shares, full queues, idle
restart and Shutdown during Stop; fixed-candidate execution is still required.

Android appearance follow-up `71c18ba` selects the existing shared light/dark palette before
Activity creation. Text over accent uses a matching foreground, and hardcoded light cards are
removed. The other four generated platform outputs remain byte-identical; video backdrop and
protocol are unchanged. Actual generated-color checks found a minimum 4.902:1 light and 6.722:1
dark text contrast, and accent-button contrast 5.258:1 / 8.916:1. Native build and visible GUI
checks remain separate. Normal `uiMode` Activity recreation samples the new colors; the existing
receiver teardown means this is not a promise of uninterrupted receiving while switching theme.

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

The opt-in `--standard-preview` build uses `com.superconnect.receiver.preview`, label
`Superconnect Preview`, and separate local data, identity and trust. The ordinary Standard ID
and all release/root variants remain unchanged; preview builds expose only Standard debug.
Actual AGP metadata confirmed the preview ID and matching instrumentation target, with no
release/root tasks. Composition checks reject an ordinary APK presented as Preview and reject
missing AAPT2 or fixture mode. A final signed/manifest-checked APK is still required after the
current source fixes; metadata alone is not an installation or upgrade test.
