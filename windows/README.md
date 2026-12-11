# Superconnect for Windows

Windows has one Standard product, **`superconnect.exe`**, with two authorized roles:

1. **Receiver:** receive an extension/mirror/primary stream over TCP, render it and return
   keyboard/mouse input where the peer and grant permit remote control.
2. **Source:** an all-device grant exposes monitor selection and Share/Stop. Public
   Windows.Graphics.Capture supplies monitor frames; Media Foundation encodes H.264 SDR and the
   canonical secure session sends them over TCP. This profile is mirror/view-only/direct, without
   virtual-display extension, input injection, UDP, HEVC or HDR.

Share drains the Receiver before starting Source. Stop, lock, logoff, suspend and grant loss stop
Source; the Receiver can restart only after that owner is idle. These product paths and native
fixtures are not yet physical-device or release acceptance.

Portable code can be tested on the owned Linux/WSL host. Win32/D3D/Media Foundation builds and tests
run on the owned Windows host; neither runs on the Mac development machine.

## Private Windows-Linux development composition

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

Windows resolves hostnames synchronously before the numeric transport connect begins. A Stop or
reconnect cannot cancel a resolver call already in progress, so use the numeric loopback address for
the controlled WSL interoperability path.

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
only physically linked/authorized capability bits; the Rust
reducer validates typed offer/selection/commit ordering and never reads an edition name. CMake
verifies the C/Rust layouts at compile time.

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
- SC-AUTH-v1 deterministic crypto is provided by Rust; Windows supplies CSPRNG and encrypts per-Mac
  secrets at rest with DPAPI.
  Enrollment secrets are persisted only after the Mac proves successful decryption, and native
  Windows CI checks HMAC, P-256 ECDH/HKDF and AES-GCM against `proto/auth-vectors.json`.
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
- Windows owns a strict, bounded `SC-EMAIL-ACTIVATION-v1` client DTO/state machine. It sends only
  canonical request JSON through an injected account transport, uses the returned session as a
  short-lived Bearer credential, and wipes the six-digit code owner after every outcome. The
  approved direct-checkout callback carries no price, SKU, payment flag, account subject or grant.
- `WindowsCommercialAccess` re-verifies device-bound `SC-LICENSE-v1` grants before caching them with
  current-user DPAPI. Its listener fence is operation/generation-bound; missing, tampered, expired,
  revoked or wrong-device cache state remains locked. The portable fake seam is tested here, while
  the real service endpoint and device-proof exchange remain injected deployment effects.
- F11 toggles the single borderless-fullscreen window only while input remains local. Per-monitor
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
is disabled.

## Next real-device slices

Implement and verify in this order so each failure has one owner:

1. Accept the integrated Source on a real monitor and receiver, including slow-writer continuity
   and clean Source/Receiver role switching.
2. Run both Windows→receiver and source→Windows TCP/H.264 sessions, including first enrollment,
   remembered peers and recovery after disconnect.
3. Add mDNS discovery; until then use the Mac app's existing manual-IP entry with Windows TCP 8888.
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

For Source, activate an all-device grant, enter the receiver's host (TCP port `8888`), select a
monitor and choose Share. Approve first pairing on the receiver. Stop returns to receiving after
capture/encoder/transport cleanup. Do not use a test grant or the headless test harness as evidence
that this ordinary user flow has passed.
Changing the monitor's resolution or rotation during sharing currently stops Source; choose the
updated monitor and Share again. Live encoder reconfiguration is not implemented.

## Commercial activation boundary

Windows direct distribution may open only the approved provider checkout. The client does not embed
or infer a provider URL, email normalization, server HMAC, payment result or grant claim. Email
verification creates an account-control session; the composition root still requires provider-
verified payment, the existing P-256 device proof and a valid signed `SC-LICENSE-v1` grant before
the authorized role is composed. The existing legacy Windows composition is receiver-only for a Supporter grant; an all-device grant
may also expose its implemented Source profile. This describes the current legacy implementation,
not the current directed grant policy in [MONETIZATION](../docs/MONETIZATION.md). Windows Direct
SDK 1.3 adoption and paid release remain deferred under PROPOSAL; do not infer them from an internal
G1 build. Email login alone cannot start either role.

## Portable verification

Every CMake configuration resolves Cargo, rustc and rustdoc from the exact version in
`../rust-toolchain.toml` and requires `../release/TOOLCHAINS.lock.json`; a global moving Rust
installation is not accepted. GitHub Actions is disabled; the inert workflow is historical command
reference only. A formal receipt from an owned Windows host records the source SHA, compiler,
linker and SDK identities. Portable tests on another OS cannot replace that execution.

```sh
cmake -S windows -B build/windows-rust
cmake --build build/windows-rust
ctest --test-dir build/windows-rust --output-on-failure

zsh tools/check-windows-capability-intent-v2-wire.sh
```

## Windows build

### Opt-in Windows to Android lab

`superconnect_windows_android_lab_tests` is a separate test executable, never the Standard app's
authorization path. Both modes use production Runtime/SourceSession/MF/transport with in-memory
paired test credentials. The default synthetic mode uses test-owned D3D frames; real-WGC mode uses
the production monitor capture owner. Neither mode grants a licence to the Standard app.

Build on the owned Windows host from the same checkout used for the Android receiver:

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
neither mode establishes physical Android scanout, latency, sustained quality, normal account/UI
flow or release signing.

### Private G1 Mac-peer build

The approved internal target is opt-in and remains separate from Standard. It uses its own visible
identity, pairing/settings namespace and existing native Source/Receiver effects. It supplies no
paid grant, public download or cross-peer acceptance.

```powershell
cmake -S windows -B build/windows-g1 -G "Visual Studio 17 2022" -A x64 -DSUPERCONNECT_BUILD_WINDOWS_G1_MAC_PEER_INTERNAL=ON
cmake --build build/windows-g1 --config Release --target superconnect_windows_standard superconnect_windows_g1_mac_peer_internal
ctest --test-dir build/windows-g1 -C Release --output-on-failure -R "^superconnect_windows_g1_mac_peer_internal_artifacts$"
```

The artifact check reads the actual PE identities, exports and link maps of both executables.
The synthetic capture/encoder, Source runtime and loopback Stop tests can be selected separately
after building their matching targets. Ordinary application/profile, interactive capture, real
peer, signing and Store checks retain their own inputs; a selected host test set does not close them.
Use Git Bash to install/verify the private push guard in a native checkout before private delivery;
the tracked extensionless entrypoints must retain LF bytes even when Windows defaults to CRLF.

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

The planned Windows Standard offering follows the one-time **CNY 28.00 Supporter**
and **CNY 68.00 all-device** policy, through Microsoft Store or the approved direct-checkout
channel when its release conditions are met. Current direction availability remains governed by
[PROPOSAL](../docs/PROPOSAL.md) and [MONETIZATION](../docs/MONETIZATION.md). It does not contain
Free/VIP editions, subscriptions or a local entitlement switch. Reserve the
real Partner Center package identity first, install the matching code-signing certificate in the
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
prove Partner Center acceptance, Store re-signing, a paid purchase, install/upgrade behavior or
physical-device latency; those facts must be captured from the exact Store flight before the listing
is marked submission-ready.

The receiver reserves **Right Alt** as the default local escape key while remote control is captured.
The hook callback only makes a constant-time decision and enqueues work; network I/O must never run
inside a Windows hook callback.
