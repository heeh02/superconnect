# iPadOS adapter and launch contract

> Source audit baseline: `69c976be`, 2026-09-05. The Standard Xcode target contains the
> foreground Receiver plus an iPadOS 27 system-picker Source, canonical Rust Auth/Record/session/
> capability handling, VideoToolbox H.264 encode/decode and bounded presentation. Clean unsigned
> iPhoneOS Release compilation passes. The repository still lacks an Apple Distribution IPA and
> physical-device capture/presentation/latency evidence, so this is not a shipping claim.

## Product and commercial boundary

iPadOS joins the single `standard` product family. There is no Free/VIP target, local unlock or
subscription. The Store shell cannot cast until StoreKit purchase/restore is validated by the
license service and produces a signed `supporter` (CNY 28.00) or `all-device` (CNY 68.00) grant.
Build scripts must not silently substitute nearby price points.

Store receipts are local to their storefront and never grant directly. Cross-platform restoration
requires the account, Store-server validation and signed-license backend tracked in the commercial
launch plan. Service configuration and earlier email tests do not prove a Store purchase-to-casting run.

The current source now includes a StoreKit 2 effect, a pure purchase/restore coordinator and a
strict HTTPS Store-reference transport. It loads only the two configured non-consumables, supplies
the server-issued `appAccountToken`, handles pending completion through `Transaction.updates`, calls
`AppStore.sync()` only after an explicit Restore tap, and reconciles `currentEntitlements`. A
StoreKit `.verified` value is submitted only as a transaction ID to `/v1/store/verify`; it never
sets the runtime grant. The transaction is finished only after the Store-reference service accepts
it, and the UI remains locked in `awaitingSignedGrant` until the canonical challenge/enroll/refresh
device-proof exchange returns a Rust-verified SC-LICENSE token. The exchange owns a ThisDeviceOnly
P-256 key, verifies the enrollment thumbprint, stores only a device-bound monotonic Keychain cache,
and removes that cache on invalid token, wrong device or failed post-revocation refresh. The
grant-change owner removes the locked view and starts the receiver only after successful Rust
verification; grant loss first closes the session/listener/video pipeline and then restores the
locked view. The
checked-in app configuration is `PRODUCTION`, with a public trust key and HTTPS endpoints.
Missing or invalid configuration and missing verified grants remain locked. Actual Store products,
transactions and physical-device behavior require separate evidence.

## Supported role order

### Phase A: iPad receiver

The iPad Receiver accepts the current macOS, Android, HarmonyOS and iPadOS Source paths. Windows
joins this sender list only after its Source is implemented and verified:

- a SwiftUI/UIKit app owns lifecycle, permissions, presentation and user-visible disconnect;
- Network.framework owns TCP/UDP sockets; Bonjour and the local-network privacy prompt own discovery;
- the Rust listener reducer owns bind attempts, bounded retry backoff, stale timer rejection and
  stop ordering; `NWListener` only executes typed start/stop effects and reports bind completion;
- the existing Rust static archive owns SC-AUTH-v1, SC-RECORD-v1, frame/input/video codecs, session,
  admission, capabilities, recovery, media state and receiver progress/presentation decisions;
- VideoToolbox explicitly decompresses supported H.264 access units and reports decoder output;
- `AVSampleBufferDisplayLayer` or a measured Metal presentation path owns final display;
- touch, hardware keyboard and Apple Pencil/coalesced input remain a later receiver milestone; the
  Rust input ABI wrapper exists, but no input UI/callback is part of the first product target;
- Keychain stores pairing secrets; secrets, plaintext frames and receipts never enter logs.

`IPadSessionArtifactOwner` provides the sole in-memory owner for authentication artifacts, the
active pair secret, both challenges and the enrollment envelope. The responder stores only artifact
IDs, clears the owner with `defer` after Record preparation, and repeats the same idempotent
zeroization on cancellation, fatal termination and deinitialization. Private enrollment scalar and
derived pair-key temporaries are overwritten on every return path.

The Receiver is foreground-scoped. Its listener and video presentation stop on backgrounding;
external-display modes and Picture in Picture require separate lifecycle and App Review evidence.
The Source has a different system-mediated capture lifecycle, described below.

### Phase B: iPad source on iPadOS 27+

The current iPad Source targets ScreenCaptureKit and the system `SCContentSharingPicker`, with an
explicit user selection before capture. Current Apple documentation says ScreenCaptureKit replaces
ReplayKit for iOS/iPadOS streaming and no longer requires the old broadcast extension; the former
`RPBroadcastSampleHandler` route is deprecated and must not become new production code. A local
Xcode 27 SDK type-check proved `SCContentSharingPicker` and `SCStream` are available only from
iOS/iPadOS 27.0; they fail a 26.0 deployment target. Therefore older supported iPads remain
receiver-only unless Apple exposes another supported capture API. The App uses `present()` for
full-display selection rather than the separate current-application picker. It declares the
`screen-capture` background mode and does not stop an approved Source merely because the scene
enters the background. This follows Apple's [Capturing screen content on iOS](https://developer.apple.com/documentation/screencapturekit/capturing-screen-content-on-ios)
contract; background continuity still requires physical-device validation. Protected video, system
UI and app-specific capture restrictions remain platform policy. No microphone/audio background
mode is enabled by this video-only path.

The system-picker Source is now part of the formal Xcode Sources phase and is exposed only to an
AllDevice grant on iPadOS 27 or newer. Host tests prove canonical encrypted composition; signed-
device capture, lifecycle and App Review evidence remain required before public availability.
Public iPadOS APIs do not provide arbitrary system-wide remote input injection into other apps.
Therefore iPad-as-source is initially view-only or uses controls inside the Superconnect app. Full
desktop-style symmetric remote control must not be advertised for stock iPadOS.

## Universal-core archive and adapter boundary

The portable archive target matrix includes:

- `aarch64-apple-ios` for devices;
- `aarch64-apple-ios-sim` for Apple Silicon simulators;
- `x86_64-apple-ios` for Intel simulators.

The iPad adapter must not fork the core, translate protocol JSON in Swift, implement a second record
layer or add Apple-only semantics to the Rust state machines. A thin C/Objective-C bridging header
may normalize module import and ownership, while Swift owns OS objects and copies bytes at FFI
boundaries. The archive must be built by the same pinned Rust toolchain and checked against the same
versioned symbol inventory and ABI identity as other platforms.

`tools/check-ipados-adapter.sh` type-checks the app and adapter under Swift 6 with warnings as
errors, compiles the AppIcon catalog, validates the C bridge and privacy plists, and rejects platform
JSON codecs, ReplayKit and retired SKU names. The shared archive verifier checks both CPU and Apple
Mach-O platform for every object, so macOS and arm64 Simulator archives cannot impersonate a device
iOS archive. `build-app-store.sh` then requires one pinned Apple team, verifies both archived and
exported signatures and publishes exactly one IPA without overwriting an existing artifact. It never
substitutes a host archive, ad-hoc signature or Swift fallback.

## Low-latency acceptance

Host and simulator tests may prove buildability, wire parity and deterministic decisions. Only a
signed build on physical iPads can prove media or interaction latency. Every measured run binds:

- source and receiver build/version/commit and Core ABI identity;
- device model, OS version, codec, resolution, refresh rate and transport;
- capture, encode, first byte, last byte, decode and enqueue timestamps; `presented` is required only
  when a trustworthy platform callback exists and must otherwise remain absent/zero;
- input sample, send, receive, injection/effect and visible-response timestamps;
- packet loss, retransmit/fallback, thermal state and dropped-frame counters.

The initial device matrix needs at least one current 60 Hz iPad and one ProMotion/Apple Pencil iPad,
USB or wired-network where legally available, clean Wi-Fi and impaired Wi-Fi. Claims such as
"120 Hz" or "ultra-low latency" require distributions from the exact signed store candidate, not a
single best-case frame or simulator run.

The generic evidence validator accepts `presented.status=unavailable` for honest pipeline
diagnostics, but that result cannot authorize a latency claim. Formal iPad acceptance must run
`tools/validate-device-evidence.py --expected-platform ipados --require-presented` against the exact
App Store v2 manifest. Presentation then needs platform/compositor feedback or an externally bound
display measurement, never the renderer enqueue callback.

## App Store acceptance

Before submission the project needs a selected full Xcode installation, Apple Developer membership,
Paid Apps Agreement, banking/tax setup, permanent bundle IDs, distribution certificates and
profiles, privacy/support URLs, local-network and capture purpose strings, screenshots and reviewer
notes. Mainland-China availability also requires an explicit filing/qualification determination in
App Store Connect; it must not be inferred from a successful TestFlight upload.
The final archive must pass `xcodebuild archive`, export, signature/entitlement inspection and
TestFlight installation. TestFlight does not exercise the paid App Store transaction; production
availability is claimed only after both configured products can be purchased/restored as intended
and installed by an external test account in the selected region.

The product uses StoreKit one-time digital products. “Restore” reconciles current transactions with
the license service; a local receipt, editable preference or StoreKit verification alone cannot
grant access. The host fixture proves purchase, pending, cancellation, restore de-duplication,
revocation update, server rejection and authentication-mutation behavior, but is not a Store
sandbox or paid purchase result. A second Rust-generated cross-language fixture proves the iPad
audience grant, device proof, enrollment, refresh, cache restore and cache-deletion paths.

## File transfer comes after casting

File transfer is deliberately out of the first casting release. Once every advertised casting role
has signed-device evidence, design `SC-FILE-v1` as a capability-negotiated channel over the existing
authenticated session. It must have a new record type and independent key/counter domain rather
than reuse CONTROL, plus:

- explicit per-transfer sender and receiver consent;
- canonical metadata with safe names, byte length and content hash;
- bounded chunks, resume offsets and final whole-file verification;
- quotas, free-space checks, cancellation, timeout and crash-safe temporary files;
- no symlink/path traversal, silent overwrite or executable auto-open;
- device evidence for interruption, resume, duplicate, tamper and out-of-space failures.

File transfer must not delay correctness work on capture, encode, transport, decode, presentation,
input and recovery.
