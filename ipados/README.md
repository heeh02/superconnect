# Superconnect iPadOS adapter

The iPad app is free. It uses Rust for protocol decisions and Apple's native APIs for discovery,
pairing storage, capture, codec and presentation.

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
  user stop, picker cancellation, stream error and loss of capture permission still terminate Source.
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

After Core validation the app starts secure reception and discovers nearby receivers on supported
systems. On iPadOS 27 or later, choosing a receiver explicitly suspends local reception, connects,
negotiates the stream and opens the system screen picker. Duplicate or stale session callbacks
cannot start another picker. Stopping restores reception in the foreground.

Run `zsh tools/check-ipados-adapter.sh --structure-only` on Linux or macOS to check source
ownership, project membership, authentication and release fixtures.
Run `zsh tools/check-ipados-adapter.sh` with the required Xcode SDK for type checks, host tests and
unsigned device linking. This check uses the canonical Rust archive. Physical display, signed
installation, background operation and system picker interaction require device verification.

Install the device and Apple Silicon simulator Rust targets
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
provide the three Core archive/receipt/manifest variables and a new `SC_IPADOS_OUTPUT_IPA`, then run
`build-app-store.sh` with that plist. The script verifies source provenance and Rust archive
architecture, refuses an existing output, archives
the only Standard target, verifies the archive team and the exported Apple Distribution signature,
certificate pin, App Store profile, application/team entitlements and `get-task-allow=false`, exports
exactly one IPA and publishes it without overwriting an existing file. It cannot substitute for
TestFlight or physical device acceptance.

After export, create an iPadOS-specific Mac v3 base and bind the IPA with
`tools/ipados_release_manifest_v3.py`. The v3 release set retains the physical iPadOS build,
cross-platform release build, content-addressed IPA, Apple signer/team inspection receipt and
generated `aarch64-apple-ios` full Core ABI identity. The older v2 binder remains only for legacy
evidence compatibility and is not the current release authority.
