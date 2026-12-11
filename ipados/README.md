# Superconnect iPadOS adapter

This directory is the thin Apple-platform adapter for the single Standard product. It is not a
second protocol implementation and does not define a Free/VIP edition.

- `IPadCoreABI.swift` validates and calls the canonical versioned Rust ABI.
- `IPadH264Decoder.swift` is the explicit asynchronous VideoToolbox decoder; decoder callback and
  renderer enqueue are separate evidence stages.
- `IPadCanonicalReceiverProgress.swift` projects receiver-complete, decoder-submit, decoder-output
  and render-called facts into the Rust reducer, then retires the observation without claiming that
  the frame was visibly presented.
- `IPadReceiverDisplayView.swift` is the foreground low-buffer renderer surface.
- `IPadH264SampleBuilder.swift` converts bounded Annex-B access units into compressed CoreMedia
  samples; `IPadH264Decoder.swift` owns VideoToolbox decode and
  `AVSampleBufferDisplayLayer` owns final presentation. Its renderer API serves iOS 17–26, while
  iOS 27 uses the render-synchronizer receiver API and explicit sample-buffer ownership transfer.
- `IPadVideoPipelineWorker.swift` and `IPadH264VideoProcessor.swift` keep sample construction,
  VideoToolbox submission and decoder waits off MainActor with bounded generation-fenced work.
- `IPadLocalNetworkTransport.swift` owns Network.framework bytes only; Rust owns authentication,
  records, framing and protocol decisions.
- `IPadSourceReceiverDiscovery.swift` owns Source-side Bonjour endpoint discovery and ignores TXT
  metadata; `IPadSourceScreenCapture.swift`, `IPadSourceH264Encoder.swift` and
  `IPadSourceMediaPipeline.swift` keep system capture and VideoToolbox work behind the explicit
  App action.
- On iOS 27+, `IPadSourceScreenCapture` uses `SCContentSharingPicker.shared.present()`, Apple's
  full-display picker entrypoint; `presentForCurrentApplication()` is the separate in-app-only
  entrypoint and is not used here. The App target declares `UIBackgroundModes=screen-capture`,
  so an already authorized full-display stream may continue while the App is not frontmost. This
  Source remains video-only and does not add ReplayKit, microphone, camera, or a broadcast
  extension. See Apple's [Capturing screen content on iOS](https://developer.apple.com/documentation/screencapturekit/capturing-screen-content-on-ios)
  documentation. Receiver suspension/fullscreen exit remains a separate scene effect; explicit
  user stop, picker cancellation, stream error and grant revocation still terminate Source.
  The host callback regression can be repeated with
  `python3 ipados/Tests/test_ipados_background_lifecycle.py`; this proves callback effect selection,
  not signed-device background capture.
  Picker-cancel cleanup can be repeated with
  `python3 ipados/Tests/test_ipados_source_cancellation.py`; it exercises the production
  cancellation callback bodies with host-owned effects, not an actual system picker.
- `IPadSourceSession.swift` is the canonical Initiator/Host session. It negotiates intent-v2
  Mirror/windowed/view-only/reliable/direct with a legacy capability fallback and sends only after
  record activation, capability commit and completed video configuration.
- `IPadResponderSession.swift` drives the canonical Rust responder reducer, SC-AUTH, capability
  negotiation and SC-RECORD before any video reaches the display callback.

The App composition exposes the source entry only for a verified all-device grant on iPadOS 27 or
newer. It pauses the receiver before a source session, requires the system screen picker after the
user action and restores the receiver after source shutdown. Supporter and unauthorised states do
not expose or enable that entry.

The repository currently proves strict SDK type-checkability plus a host-executed canonical
responder handshake/record/replay test and reducer-checked progress through renderer enqueue. It
also performs a real unsigned Release compile/link of the Xcode target with non-executable ABI
stubs. That integration build is deliberately not a Rust archive, runnable candidate or release
artifact; it does not prove a signed IPA, physical-device decode, visible presentation or latency.

The Standard target also contains the StoreKit 2 purchase/restore adapter. It accepts only the two
configured non-consumables, binds purchases to a server-issued app-account UUID, invokes
`AppStore.sync()` only from an explicit Restore action and submits only a minimal transaction ID to
the authenticated Store-reference endpoint. StoreKit never writes the runtime grant, and a
server-accepted transaction remains locked until the separate signed device-grant refresh succeeds.
That refresh uses a ThisDeviceOnly P-256 key, canonical SC-DEVICE-PROOF-v1, strict authenticated
challenge/enroll/refresh HTTP and the Rust commercial verifier before writing a device-bound
monotonic Keychain cache. The checked-in configuration supplies a public trust key and production
HTTPS endpoints. Configuration is not a purchase: missing or invalid grants keep casting locked,
and real StoreKit/provider/device evidence remains separate from host tests.
When an authenticated refresh later reports no valid grant, the app closes the receiver session,
listener and video pipeline before restoring the locked UI.

The email activation adapter implements only the client side of `SC-EMAIL-ACTIVATION-v1`: it sends
the exact one-field code request, verifies the exact session response, projects the short-lived
session as a Bearer credential, and keeps the six-digit code in one overwrite-on-exit owner. The
email URLs are deployment-injected configuration; no address normalization, HMAC or provider
behavior is reimplemented in this target. An authenticated account remains locked until StoreKit,
device proof and a signed device-bound grant have all succeeded.

For a formal paid App Store candidate, install the device and Apple Silicon simulator Rust targets
and build their canonical archives in the ignored `.build` tree. The Xcode project has one app target:

```bash
rustup target add --toolchain 1.97.1 \
  aarch64-apple-ios aarch64-apple-ios-sim
ipados/build-core-archives.sh
```

The builder refuses a missing target, resolves `cargo`, `rustc` and `rustdoc` from the same pinned
toolchain, and verifies that the resulting archives contain physical-iOS and simulator Mach-O
objects respectively. Use the printed `ipados_core_device_archive` and
`ipados_core_device_receipt` paths as `SC_IPADOS_CORE_ARCHIVE` and
`SC_IPADOS_CORE_RECEIPT`; also pass the adjacent `core-abi-manifest-v1.json` as
`SC_IPADOS_CORE_ABI_MANIFEST`. The receipt binds the archive to the clean source SHA, Cargo.lock,
Rust/toolchain locks and exact target ABI manifest. The simulator archive is development-only and
cannot satisfy the App Store builder.

Copy `store/ExportOptions-AppStore.example.plist` outside Git and replace its team ID, then provide
the same pinned team through `SC_IPADOS_DEVELOPMENT_TEAM` and `SC_IPADOS_EXPECTED_TEAM_ID`. Set
`SC_IPADOS_EXPECTED_CERT_SHA256` to the pinned Apple Distribution leaf certificate fingerprint,
provide the three Core archive/receipt/manifest variables, the matching canonical commercial
archive as `SC_IPADOS_COMMERCIAL_ARCHIVE`, and a new `SC_IPADOS_OUTPUT_IPA`, then run
`build-app-store.sh` with that plist. The script verifies source provenance and Rust archive
architecture, refuses an existing output, archives
the only Standard target, verifies the archive team and the exported Apple Distribution signature,
certificate pin, App Store profile, application/team entitlements and `get-task-allow=false`, exports
exactly one IPA and publishes it without overwriting an existing file. It cannot substitute for
TestFlight, device acceptance or a paid test purchase.

After export, create an iPadOS-specific Mac v3 base and bind the IPA with
`tools/ipados_release_manifest_v3.py`. The v3 release set retains the physical iPadOS build,
cross-platform release build, content-addressed IPA, Apple signer/team inspection receipt and
generated `aarch64-apple-ios` full Core ABI identity. The older v2 binder remains only for legacy
evidence compatibility and is not the current release authority.
