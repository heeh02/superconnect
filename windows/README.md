# Superconnect for Windows

The Standard app, **`superconnect.exe`**, starts directly in the device hub. Both roles
are free and work over a local connection without an account or internet service.

- **Receive a screen.** Give the other device your Windows address and TCP port 8888.
  On first connection, check the device name before approving the pairing prompt.
  The app displays H.264 extension, mirror or primary streams in a separate window.
  Remote input requires a negotiated control profile and explicit user action.
- **Share a screen.** Enter the receiver address, select a monitor and choose Share.
  Windows.Graphics.Capture and Media Foundation send H.264 SDR over authenticated TCP.
  This role shares a view-only mirror. It cannot inject input or create a virtual display.

Sharing waits for the Receiver to stop. Stop, lock, logoff and suspend end sharing.
The listener can restart once the Source is idle. Peer identity and pairing credentials
remain in the existing Windows profile, with secrets protected by current-user DPAPI.
The Sender and Receiver still require authentication, including over loopback.

Build and test the portable modules on Linux or WSL. Use Windows to verify the native
GUI, D3D11 renderer, codecs, monitor capture and installer.

## Windows-Linux development build

The separate `superconnect-windows-linux-development-internal.exe` is available only when the
CMake option `SUPERCONNECT_BUILD_WINDOWS_LINUX_DEVELOPMENT_INTERNAL` is explicitly enabled. It is
an internal development composition, stays out of install/package targets, and does not change
Standard or the private G1 Mac-peer product. It uses the existing CNG pairing prompt and secure
session flow with a Mirror/Windowed/TCP view-only profile.

Its Receiver binds only `127.0.0.1:8890`. For Windows Source to a Linux Receiver, enter the numeric
address `127.0.0.1:8891`. Source accepts `host` (default TCP port `8888`) or
`host:port`; IPv6 literals can use `[::1]` or `[::1]:port`. Invalid addresses and ports are rejected
before a Share intent can stop or replace the current session. Windows Receiver identity and paired
secrets use separate Windows-Linux development namespaces.

Hostname resolution shares the cancellable connector deadline described below. The controlled
WSL interoperability path still uses the numeric loopback address so its result does not depend
on DNS or multicast forwarding through WSL.

## Nearby receiver selection

The Source page has an optional **Find devices** action. It browses receivers advertising
`_superconnect._tcp` and fills the address only after a device is selected; selection does not
connect or approve a peer. Review the address and choose Share. A new peer still requires
approval on the receiver.
The scan is bounded and can be cancelled. Manual address entry remains available when multicast
discovery is unavailable. This change does not advertise the Windows Receiver on the network.

Native controlled-callback and real popup navigation tests passed. A temporary self-registration
test observed its own service records but did not obtain a resolved address before cancellation.
Actual receiver discovery across separate devices remains an acceptance requirement; see the
[product audit](../docs/audits/productization-20261228.md).

## Rust core boundary

Both roles use the canonical Rust static library for the portable hot path:

- frame encoding and incremental frame decoding;
- fixed-layout INPUT encoding/decoding;
- pointer-movement replaceability classification;
- remote-input ownership and Right Alt escape transitions;
- receiver admission and the complete responder session phase/effect reducer;
- role/projection/TCP capability negotiation, including the frozen legacy extend binding.

The Core boundary is the versioned C ABI in `../core/include/superconnect_core.h`.
The separate `../transport/include/superconnect_transport.h` is the opt-in TCP effects ABI and stays
outside the Core manifest. Rust transport owns numeric connect/listen/accept/read/write effects and
TCP_NODELAY. Windows keeps DNS resolution in the Source adapter, DPAPI/CNG entropy, pairing UI,
capability-effect execution, Media Foundation, D3D11 and Raw Input. Each role uses one Rust
`ScSecureConnectionV1` owner for authentication,
Record activation, framed ingress and session effects. Source uses the transport's bounded writer
for accepted Source writes; Receiver retains one native ordered scheduler and uses Rust write-through
so final-ACK completion remains tied to local socket-write completion. The Receiver separately owns
admission. Product composition injects
only the supported capability bits. The Rust
reducer validates typed offer/selection/commit ordering and never reads an edition name. CMake
verifies the C/Rust layouts at compile time.

The native Settings page offers **Clear pairing and quit**. The confirmation defaults to No.
On confirmation, the application drains its Source and Receiver sessions before removing local
pairing records. Close other running Superconnect instances first. Reconnecting requires pairing
again and may require removing the old record on the other device. If a record is locked or cannot
be removed, the application reports that the reset was incomplete after stopping this session.

The Source adapter uses asynchronous Winsock name resolution. The host lookup and all
numeric TCP attempts share one ten-second connector deadline. Stop cancels a pending lookup
and discards late results. Windows can continue work inside a legacy name provider after
cancellation. The completion callback retains its request storage independently of the session.

The real Windows GUI product and portable tests require the Rust archive; configure fails closed
if Rust is unavailable. The former enable option has been removed; explicitly passing its old `OFF`
value is only a negative fail-closed probe and cannot configure a product or test graph. The former
`ReceiverConnectionAdmission` C++ reducer is deleted rather than retained as a second authority;
shared admission vectors now replay through the Rust-backed product adapter, and the product
source/link graph references only that adapter. The Standard root contains only identity, resource
metadata and authorized capability bits; GUI, TCP receiver, decoder, renderer and input return stay
shared.

Frame, INPUT and SM video-metadata adapters under `src/core` call Rust unconditionally. Their golden
and malformed-input tests exercise those canonical adapters; no C++ codec fallback remains.

## Current status

- Rust Frame codec and incremental decoder active through the Windows product adapter.
- Rust byte-exact 44-byte INPUT codec active against the shared golden vector.
- Transport-independent receiver session drives the Rust secure-connection ABI, gates media before
  `NotifyReady`, and retains only a bounded platform artifact table.
- `ScCapabilityNegotiation` is active on the real receiver path. Typed peers must commit the exact
  mirror/primary/extend intent; legacy peers retain receiver/host/extend/TCP and cannot silently
  downgrade a requested mirror or primary session.
- `capability_intent_profile_v2` and `capability_intent_v2` are active when both peers explicitly
  advertise version 2. A thin C++ adapter calls the canonical Rust JSON codecs and executes effects;
  the Rust v2 reducer owns profile intersection and offer/selection/commit ordering. Missing or non-2 peers use
  v1; malformed, duplicate or mixed selected-v2 input fails closed. Standard authorizes the complete
  implemented extend/mirror/primary profile, and no projection choice is inferred from v1 bits.
- The real GUI routes input capture through typed `ScInputOwnership` events/effects. Win32 retains
  hooks, raw input, socket enqueue and Right Alt recognition; generation and operation IDs make
  stale disconnects and late driver callbacks inert.
- The shared Rust transport owns numeric TCP connect/listen/accept/read/write and TCP_NODELAY.
  Source uses its bounded Rust writer; Receiver keeps one native outbound scheduler and writes
  through the Rust stream directly. Accepted streams explicitly use blocking reads, NODELAY and the
  existing one-second read poll for Stop and unauthenticated hello/proof deadlines.
- SC-AUTH-v1 deterministic crypto is provided by Rust; Windows supplies CSPRNG and encrypts per-peer
  secrets at rest with DPAPI.
  Enrollment secrets are persisted only after the peer proves successful decryption, and native
  Windows CI checks HMAC, P-256 ECDH/HKDF and AES-GCM against `proto/auth-vectors.json`.
- Source first tries an asynchronous H.264 hardware transform on the capture adapter. A D3D11 video
  processor converts BGRA to NV12. The transform must return one access unit for each submitted
  frame with the same timestamp. An incompatible adapter, missing transform, missed event deadline
  or invalid output switches the rest of that generation to Microsoft's synchronous H.264 encoder.
  The fallback reuses the same raw frame and must supply a fresh IDR with SPS/PPS before sending.
  A driver call itself may still block outside the event wait deadline.
- H.264 Annex-B decoding implemented with the Microsoft Media Foundation decoder in low-latency mode.
- The decoder binds an `IMFDXGIDeviceManager` only when the MFT reports D3D11 awareness. Hardware NV12
  `IMFDXGIBuffer` surfaces go directly to the D3D11 video processor; unsupported drivers retain the
  CPU-copy/upload fallback. If DXVA media-type negotiation fails for a particular driver or stream,
  the decoder automatically unbinds D3D11 and renegotiates software NV12 instead of dropping the
  session. A typed `Degraded` presentation fact exposes the fallback without replacing connection
  state with an arbitrary status string.
- NV12 presentation uses the D3D11 video processor and a two-buffer flip swap chain.
- Raw Input plus low-level keyboard/mouse suppression returns relative mouse, buttons, wheel and
  keyboard events to the Mac. Hook callers take a short-lived session snapshot and only enqueue;
  pointer coalescing cannot cross a click or key edge.
- Windows keyboard conventions map `Ctrl` to Mac `Command` and `Alt` to Mac `Option`. Right Alt is
  the local-only escape; pressing a Windows key also releases capture so shell/security shortcuts
  such as `Win+L` remain local.
- Right Alt down immediately starts release, while both Right Alt edges remain local-only. Focus
  loss, Windows session lock, suspend and the active connection's disconnect each execute one
  release/reset transaction; an unavailable reset transport still completes locally.
- Low-level hooks ignore injected keyboard/mouse events, preventing native input feedback loops.
- The Standard window uses a typed presentation model for listening, authentication,
  approval, capability commit, anchor readiness, streaming, recovery, degradation and failure.
  Listener/session/admission/capability/media/input facts carry a connection generation, so stale
  callbacks cannot repaint a new session.
- F11 toggles local fullscreen on view-only builds. Input-capable builds also require local
  input ownership. Per-monitor
  DPI, responsive layout, minimum client size and idempotent close semantics are explicit. Fullscreen
  hides the persistent header and exposes an edge exit affordance only after intentional approach;
  Escape remains keyboard/accessibility reachable.
- The responsive canvas consumes the generated warm-white/terracotta collaboration-theme tokens.
  Right Alt's local escape contract is visible before capture; video remains visible during input
  ownership instead of being replaced by a status canvas.

Build the source and receiver product graph with MSVC/Windows SDK on a Windows host for each
frozen candidate. Native tests cover synthetic D3D texture ownership, H.264 encode/decode and injected runtime
completion ordering. They do not prove interactive monitor capture, real peer display, a trusted
installer or latency. Exact-SHA build receipts remain in private evidence. GitHub-hosted execution
is not used in this work.

The unsigned x64 development ZIP contains the Standard executable and requires the Microsoft
Visual C++ x64 runtime. It does not include an installer or the internal test programs. Its
source commit and tree, executable hash and legacy PE version are recorded in the package;
the PE version alone does not identify the candidate.

## Next real-device slices

Implement and verify in this order so each failure has one owner:

1. Accept the integrated Source on a real monitor and receiver, including slow-writer continuity
   and clean Source/Receiver role switching.
2. Run both Windows→receiver and source→Windows TCP/H.264 sessions, including first enrollment,
   remembered peers and recovery after disconnect.
3. Accept Source discovery with real advertising receivers and implement Windows Receiver
   advertisement. Until then use the Mac app's existing manual-IP entry with Windows TCP 8888.
4. Measure DXGI zero-copy activation and capture-to-present latency on Intel/AMD/NVIDIA; keep the
   CPU NV12 fallback for software decoders and incompatible drivers.
5. Add Windows UDP-v2 reassembly/epoch recovery; the current Windows receiver advertises TCP only.
6. Windows 11 real-device tests for multi-monitor DPI, keyboard layouts,
   30-minute stability, and P50/P95/P99 capture-to-present latency.

Windows native verification requires a Windows host. Signing,
installer, physical display and hardware-codec behavior need their own evidence rather than a
portable compile or a headless fixture result.

## First Windows smoke test

1. Build and run `superconnect.exe`; allow the Windows Firewall
   private-network prompt.
2. In the Mac app, add the Windows machine's LAN IP manually (port `8888`).
3. Connect in standard TCP mode. On first connection Windows asks whether to trust the Mac.
4. After video appears, click it to capture the Windows keyboard/mouse.
5. Tap **Right Alt** to return input to Windows; press **F11** outside capture mode for fullscreen.

Current media compatibility is H.264 SDR over TCP. HEVC, HDR and UDP are deliberately not advertised
until their Windows implementations and recovery behavior are tested.

For Source, enter the receiver's host (TCP port `8888`), select a
monitor and choose Share. Approve first pairing on the receiver. Stop returns to receiving after
capture, encoder and transport cleanup.
Changing the monitor's resolution or rotation during sharing currently stops Source; choose the
updated monitor and Share again. Live encoder reconfiguration is not implemented.

## Portable verification

Every CMake configuration resolves Cargo, rustc and rustdoc from the exact version in
`../rust-toolchain.toml` and requires `../release/TOOLCHAINS.lock.json`; a global moving Rust
installation is not accepted. Automatic GitHub Actions triggers are disabled; the optional manual
recipe is unused and the inert workflow remains historical command reference. A formal receipt
from an owned Windows host records the source SHA, compiler,
linker and SDK identities. Portable tests on another OS cannot replace that execution.

```sh
cmake -S windows -B build/windows-rust
cmake --build build/windows-rust
ctest --test-dir build/windows-rust --output-on-failure

zsh tools/check-windows-capability-intent-v2-wire.sh
```

## Windows build

### Opt-in Windows to Android lab

`superconnect_windows_android_lab_tests` is a separate test executable. Both modes use the
production runtime, SourceSession, Media Foundation and transport with in-memory paired
test credentials. The default synthetic mode uses test-owned D3D frames. The real-WGC
mode requires an explicit monitor choice on an interactive Windows desktop.

Build on the Windows host from the same revision as the Android receiver.

```powershell
cmake -S windows -B build/windows -G "Visual Studio 17 2022" -A x64 -DSUPERCONNECT_BUILD_WINDOWS_PRODUCT=ON
cmake --build build/windows --config Release --target superconnect_windows_android_lab_tests
```

Follow the [Android instrumentation instructions](../android/README.md#opt-in-secure-media-lab),
install both debug APKs and obtain the dynamic ADB forwarded port. Do not probe the live receiver
with an unrelated connection before the sender. Use the actual SourceTransport to connect once.
Start the Windows driver with a new, nonexistent signal path and the reachable forwarded port:

```powershell
build/windows/Release/superconnect_windows_android_lab_tests.exe --run --host 127.0.0.1 --port FORWARDED_PORT --presented-signal C:/lab/run-unique/presented.signal
```

The signal's parent directory must exist. After Android reports `MEDIA_READY` with all five local
stages at 10 and IDs 90001 through 90010, create that same signal file from another terminal:

```powershell
New-Item -ItemType File -Path C:/lab/run-unique/presented.signal
```

The driver independently waits for encrypted wire progress (four stages, final ID 90010), then
the signal, then verifies idle and capture/encoder/transport shutdown. Require driver exit 0 and
Android `INSTRUMENTATION_RESULT: status=PASS`; remove the forward and stop the owned emulator.
Missing explicit arguments returns 77 / CTest SKIP, not media PASS. Timeout after opting in is FAIL.
Preserve source/overlay hashes and both logs. Synthetic mode does not prove desktop capture.

#### Real Windows monitor capture

Use an existing unlocked interactive desktop and an enumerated monitor index. This mode leaves
capture effects unset so the runtime installs its production `WindowsSourceCapture`; a small GDI
marker window only changes visible desktop content. It does not inject replacement textures.

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File windows/tests/run_android_wgc_lab_interactive.ps1 -LabExe build/windows/Release/superconnect_windows_android_lab_tests.exe -HostName 127.0.0.1 -Port FORWARDED_PORT -PresentedSignal C:/lab/run-unique/presented.signal -MonitorIndex 0
```

Create the fresh signal parent first. The launcher runs once as the current user in a temporary
Interactive/Limited task, captures output in `driver.log` next to the signal, propagates the real
exit result and removes its task in `finally`. It does not unlock the desktop, add credentials or
change remote-access services. An SSH Session 0 invocation of the EXE itself is rejected.

Keep the monitor mode stable. Wait for Android `MEDIA_READY` before creating the signal, as above;
real mode requires at least ten completions in each local stage, not IDs 90001–90010 or delivery of
every WGC callback. Source raw-frame coalescing can skip IDs; receiver-side admission is a separate
source of drops. Preserve the actual counts instead of relabelling a minimum-threshold PASS as
lossless playback. Default launcher/CTest invocation is SKIP and does not register a task.

Real-WGC mode can establish desktop capture to the Android decoder/Surface callback chain, but
neither mode establishes physical Android scanout, latency, sustained quality, normal UI
flow or release signing.

#### Window-only and encoder checks

Use an interactive test session. Run these opt-in checks from the Release build
directory. The first command captures only a visible test window created in the
same process and exercises close and restart. The second uses generated D3D11
textures and requires a compatible hardware H.264 encoder. It checks timestamps,
frame identity, forced IDR, a switch to a WARP texture and software fallback.
The WARP switch exercises an adapter mismatch. Physical GPU removal requires a separate test.

```powershell
.\superconnect_windows_android_lab_tests.exe --run --check-window-capture
.\superconnect_windows_android_lab_tests.exe --run --check-hardware-encoder
```

For a live loopback run on one Windows machine, use separate terminals. Start the
source first and copy the complete temporary name following `PAIR_CHECK`. Confirm
`target=owned-window` and the dimensions. The following example uses 640×360.

```powershell
$stop = Join-Path $env:TEMP ("sc-stop-" + [guid]::NewGuid())
.\superconnect_windows_android_lab_tests.exe --run --test-window --encoder auto --host 127.0.0.1 --port 18993 --soak-seconds 30 --stop-file $stop
```

Start the receiver promptly in a second terminal after replacing the placeholder
with that exact temporary name. Record the path printed by the first two lines.

```powershell
$approve = Join-Path $env:TEMP ("sc-allow-" + [guid]::NewGuid())
$approve
.\superconnect_windows_android_receiver_lab_tests.exe --run --port 18993 --expect-name "Desktop lab REPLACE" --approve-file $approve --soak-seconds 27
```

Only after confirming the expected peer and `PAIR_REQUEST matched=1`, write the
ASCII text `APPROVE` to that fresh path in a third terminal. The receiver accepts
one new request. Click the test window to abort. Check both process exits, the
receiver's stage counts and the source's idle state.

Use `--encoder hardware` to require hardware output and a clean hardware drain,
or `--encoder software` for the synchronous path. Add `--full-rate` to remove the
50 ms pause between animation updates. Add `--window-1080p` only when the visible
work area can fit the whole 1920×1080 test window. These flags apply only to
`--test-window`. The animation frequency, capture callbacks, sends and receiver
render calls are separate observations. `callbackToFeedbackSamples` measures from
the source's WGC texture callback to receipt of matching render feedback on that
same machine. Reports may be sparse. No optical presentation time is measured.

#### Sustained desktop checks with the normal Android activity

Use a disposable local Android emulator, a fresh test directory, and an unlocked
desktop containing only content you intend to share. Keep the monitor mode fixed.
The Windows lab uses a new in-memory identity each time. Android remembers a
successful pairing in the emulator profile. Close other receiver sessions first.

Run the native lab executable directly. The short instrumentation launcher has a
120-second timeout. These examples assume the lab executable is in the current
directory. Supply the actual emulator serial and monitor index.

```powershell
$serial = "emulator-5554"
$port = adb -s $serial forward tcp:0 tcp:8888
$stop = Join-Path $env:TEMP ("sc-stop-" + [guid]::NewGuid())
try {
    .\superconnect_windows_android_lab_tests.exe --run --real-wgc --monitor-index 0 --host 127.0.0.1 --port $port --soak-seconds 1800 --stop-file $stop
} finally {
    adb -s $serial forward --remove "tcp:$port"
}
```

Open the installed app's receiver before starting the driver. Check the displayed
`PAIR_CHECK` name and suffix before allowing it. To abort, create the specified
stop file or close the marker. Aborted runs fail. Record the first and last
advancing encrypted render reports. At least 1,800 seconds must separate them.
Failure to start, a 15-second gap without progress, a replaced session, or failure
to drain invalidates the run. The wire stages end at `renderCalled`. Obtain
independent display evidence when required.

For the other direction, forward an emulator port to the loopback-only Windows
receiver and start the receiver lab. Replace the device name with the name of the
test device you control.

```powershell
$approve = Join-Path $env:TEMP ("sc-allow-" + [guid]::NewGuid())
adb -s $serial reverse tcp:18992 tcp:18992
try {
    .\superconnect_windows_android_receiver_lab_tests.exe --run --port 18992 --expect-name "Google sdk_gphone64_x86_64" --approve-file $approve --soak-seconds 1800
} finally {
    adb -s $serial reverse --remove tcp:18992
}
```

Enter `127.0.0.1:18992` on the isolated emulator. Only after confirming the
expected peer and `PAIR_REQUEST matched=1`, write ASCII `APPROVE` to the fresh
approval path from another terminal. Grant the Android system prompt, run a
continuously changing test screen for over 30 minutes, then stop from the app.
A static screen can legitimately stop producing frames and is unsuitable for
this workload. Verify `renderSpanUs`, `maxGapUs`, disconnect, exit status and
system projection release. Both tools accept 15–7200 seconds. Shorter smoke
runs do not establish 30-minute stability.

### G1 Mac-peer test build

The approved internal target is opt-in and remains separate from Standard. It uses its own visible
identity, separate pairing and settings storage, and the existing native Source and Receiver effects.

```powershell
cmake -S windows -B build/windows-g1 -G "Visual Studio 17 2022" -A x64 -DSUPERCONNECT_BUILD_WINDOWS_G1_MAC_PEER_INTERNAL=ON
cmake --build build/windows-g1 --config Release --target superconnect_windows_standard superconnect_windows_g1_mac_peer_internal
ctest --test-dir build/windows-g1 -C Release --output-on-failure -R "^superconnect_windows_g1_mac_peer_internal_artifacts$"
```

The artifact check reads the actual PE identities, exports and link maps of both executables.
The synthetic capture/encoder, Source runtime and loopback Stop tests can be selected separately
after building their matching targets. Ordinary application/profile, interactive capture, real
peer, signing and Store checks retain their own inputs; a selected host test set does not close them.

### Product build

Use Visual Studio 2022 with the Desktop C++ and Windows App SDK/SDK workloads:

```powershell
cmake -S windows -B build/windows -G "Visual Studio 17 2022" -A x64
cmake --build build/windows --config Debug
ctest --test-dir build/windows -C Debug --output-on-failure
```

Release candidates use the shared version source at `src/product/release_version.rc.h` and produce
one Standard `superconnect.exe`. The retained signing fixture can use an ephemeral
Authenticode identity on an owned test host, run its headless Core ABI observer, check the final PE
exports/dependencies, version metadata, signer and trusted-build link map, then builds and verifies
a signed MSIX fixture. `release_core_symbols.txt` is the sole canonical allowlist: CMake derives the
link `/EXPORT:` options from it, and the final PE gate re-parses the same file and reconciles every
entry against the actual export table. An ephemeral fixture identity is test-only evidence and
cannot replace trusted release signing.

For a Microsoft Store submission, reserve the real Partner Center package identity first.
Install the matching code-signing certificate in the
current user's certificate store, prepare exact 44x44, 150x150 and 50x50 PNG assets, and package the
already signed Standard EXE and its trusted link map:

```powershell
& ./windows/build-store-msix.ps1 `
  -StandardExe C:\private\superconnect\superconnect.exe `
  -StandardMap C:\private\superconnect\superconnect.map `
  -AssetsDirectory C:\private\superconnect\msix-assets `
  -Output C:\private\superconnect\Superconnect.Standard.msix `
  -PackageName PARTNER_CENTER_IDENTITY_NAME `
  -Publisher 'CN=PARTNER CENTER PUBLISHER' `
  -PublisherDisplayName 'PUBLISHER DISPLAY NAME' `
  -CertificateThumbprint CERTIFICATE_SHA1_THUMBPRINT `
  -ExpectedCertificateSha256 CERTIFICATE_SHA256 `
  -SourceGitSha CURRENT_FULL_GIT_SHA `
  -InspectionReceiptOutput C:\private\superconnect\Superconnect.Standard.inspection.json `
  -Architecture x64 `
  -TimestampUrl https://RFC3161_TIMESTAMP_SERVICE
```

The builder refuses replacement, checks the exact certificate subject and SHA-256, re-runs the PE
artifact gate, creates the full-trust manifest, signs and verifies the MSIX, unpacks it, and confirms
that the package contains the inspected EXE and requested Store identity. Passing it still does not
prove Partner Center acceptance, Store re-signing, install/upgrade behavior or
physical-device latency; those facts must be captured from the exact Store flight before the listing
is marked submission-ready.

The receiver reserves **Right Alt** as the default local escape key while remote control is captured.
The hook callback only makes a constant-time decision and enqueues work; network I/O must never run
inside a Windows hook callback.
