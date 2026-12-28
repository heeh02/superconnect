# Superconnect for Android

The Standard build opens directly to the device home. All implemented features are free, with
no account or server activation. Choose **接收画面** to receive a paired desktop stream or
**投出本机** to select a receiver. Use a trusted local network or an explicit USB forward.
Discovery starts only in the source workspace. Sending requires a ready authenticated connection
and a fresh Android MediaProjection prompt. Returning to receiver mode stops the outgoing stream.
The Standard sender shares a view-only screen. Receiver touch, pen and keyboard events require
negotiated input ownership. The experimental gesture service remains disabled in Standard.
Pairing secrets are protected using AndroidKeyStore. Users can forget peers in the control panel.

The app can receive a Mac screen over TCP or Wi-Fi, return touch/stylus input, and expose an
explicit source workspace backed by MediaProjection. Product-specific Kotlin and resources live in
`app/src/standard`; shared receiver code stays in `app/src/main`. Frame, input, video metadata,
authentication, admission, session, capability intent, recovery, lifecycle, media ledger, receiver
progress/presentation, and input ownership decisions route through `libsuperconnect_wire.so` and the
same versioned Rust C ABI used by the other platforms.

## Modules

- `:protocol` — Kotlin value adapters for the canonical Rust wire ABI.
- `:core-wire` — mandatory arm64 JNI library linked to the full Rust core.
- `:app` — the single Standard receiver/source application.

## Build and test

Use a clean Git checkout for the native archive identity. Install JDK 17, Rust 1.97.1 with
the aarch64-linux-android target, Android SDK 35, build-tools 35.0.0, NDK 27.2.12479018,
and CMake 3.22.1. Set ANDROID_HOME and JAVA_HOME before building.

```bash
./android/gradlew --dependency-verification strict -p android \
  :protocol:test :app:assembleStandardDebug
```

The repository also provides a debug-only convenience wrapper:

```bash
android/build-apk.sh --standard --no-install
# android/superconnect-standard-debug.apk
```

### Install a separate development preview

Use this opt-in build to try Superconnect alongside an existing Standard install. The launcher
shows **Superconnect Preview**. The package `com.superconnect.receiver.preview` has separate
app data, device identity and pairing approvals. It does not update Standard or migrate trust.
Only run one receiver at a time because both installations use the same listening port.

```bash
android/build-apk.sh --standard-preview --no-install
# android/superconnect-standard-preview-debug.apk
```

The equivalent Gradle option is `-PscStandardPreview=true` with `:app:assembleStandardDebug`.
This option excludes release and internal root builds. Add `:app:assembleStandardDebugAndroidTest`
to build instrumentation for the preview package. Its test ID is
`com.superconnect.receiver.preview.test`. The normal Standard commands keep their original IDs.

### Internal debug build

The maintainer-only G1 identity has a separate, explicit debug target. It reuses the exact Standard
receiver/source and Rust/JNI composition, but keeps its existing package, data and signer identity;
it is never a release or public-download artifact:

```bash
android/build-apk.sh --root-debug --no-install
# android/superconnect-root-debug.apk
```

### Opt-in secure-media lab

`app/src/androidTest` contains a separate instrumentation APK, separate from the main application.
It composes the real receiver Session/TCP/MediaCodec pipeline with an in-memory paired test secret
and a headless EGL Surface consumer. Synthetic senders use known H.264 test-pattern frames; the
Windows real-WGC mode uses actual desktop frames. Both peers authenticate. Every observed presented
ID must have matching receive/submit/output/render facts, and both native observations and valid
Rust progress must reach at least ten frames before `MEDIA_READY`.
This proves emulator/native media behavior, not screen capture consent, physical scanout, latency,
or the ordinary application's discovery flow.

Build app and instrumentation on the owned server from one clean source SHA. For exact-SHA
evidence, refresh the canonical Core archive and relink JNI: a Gradle `UP-TO-DATE` result alone
does not prove that an archive from an earlier commit was rebuilt.

```bash
./android/gradlew -p android --dependency-verification=strict --rerun-tasks \
  :app:assembleStandardDebug :app:assembleStandardDebugAndroidTest
adb -s "$SERIAL" install -r -t android/app/build/outputs/apk/standard/debug/app-standard-debug.apk
adb -s "$SERIAL" install -r -t android/app/build/outputs/apk/androidTest/standard/debug/app-standard-debug-androidTest.apk
adb -s "$SERIAL" shell am instrument -w -r \
  com.superconnect.receiver.test/com.superconnect.receiver.SecureMediaLabInstrumentation
```

The receiver prints `JNI_SESSION_READY`, then `READY` with its device-loopback port, and waits up
to 120 seconds. In another server terminal, `adb -s "$SERIAL" forward tcp:0 tcp:DEVICE_PORT`
returns a server-loopback port. Forward that port over an authorized SSH connection to a Mac
loopback port; do not expose the ADB server or lab listener publicly. Compile the Mac tests with
the matching server-built Core before starting this bounded receiver session, then run:

```bash
SC_ANDROID_LAB_HOST=127.0.0.1 SC_ANDROID_LAB_PORT=MAC_LOOPBACK_PORT \
SC_REQUIRE_VT_ROUNDTRIP=1 SC_MAC_CORE_FFI_LIBRARY_PATH=SERVER_BUILT_APPLE_CORE_DIRECTORY \
  bash mac/test-core-active.sh --skip-build --filter MacSourcePrivateReceiverAndroidLabTests
```

Without the endpoint variables the Mac test explicitly skips. A successful run requires Mac's
real write completions, encrypted receiver progress and close observation, plus Android's
`MEDIA_READY` and `INSTRUMENTATION_RESULT: status=PASS`. Preserve both logs and APK/Core hashes.
Remove the ADB/SSH forwards afterwards. The runner closes its session, decoder and Surface before
finishing; do not treat the instrumentation command's shell exit code alone as a passing result.

For a Windows sender, use the [Windows opt-in lab](../windows/README.md#opt-in-windows-to-android-lab).
On a Windows/WSL host, verify Windows can reach the WSL loopback forward without a Mac relay.
Receiver progress on the wire has four stages through RenderCalled; the local Android snapshot
additionally tracks Presented. Wait for this instrumentation's `MEDIA_READY` before signalling the
Windows test to close, then require both Windows exit 0 and Android `status=PASS`. The fixed peer
name `mac-source` is a shared test identity, not a claim that the Windows sender is running macOS.

The lab uses the same decoder-recovery callbacks and recovery-anchor owner as the application.
It reports `submitAccepted`, `submitRejected`, `syncGateDropped` and `keyframeRequestCalls` to
distinguish decoder admission from actual codec submission. On recovery, Rust retires the previous
tracked lineage; late native callbacks may therefore outnumber current valid Rust progress. The
barrier waits for both thresholds instead of counting those late callbacks as current progress.
Do not interpret threshold-oriented runs or their differing frame totals as a latency/quality
benchmark. Normal keyframes are passed to Rust as facts; enhanced recovery ACK identities remain
separately bound to the matching decoder callbacks.

### Build verification

The wrapper delegates compilation, manifest/resource merging, native packaging and debug signing to
the checked-in Gradle 8.9 graph with strict dependency verification. Its final composition gate proves
the Standard DEX/native closure and rejects retired product markers and codec shadows. Debug output is
not release evidence.

Focused host gates include:

```bash
bash tools/check-android-wire-active.sh
bash tools/check-android-auth-active.sh
bash tools/check-android-session-active.sh
bash tools/check-android-standard-source-session-active.sh
bash tools/check-android-recovery-native-boundary.sh
zsh tools/check-android-product-compositions.sh <standard.apk>
```

## Device bring-up

Wireless uses the `_superconnect._tcp` service after SC-AUTH-v1 pairing. Wired development uses
`adb forward tcp:8888 tcp:8888`; the Mac companion owns the corresponding ADB tunnel. Unknown LAN
peers and USB-forwarded peers both require explicit first pairing. All TCP listeners require
SC-AUTH-v1 and authenticated records. Older USB senders without mutual authentication cannot connect.
Each session starts with input paused. In a negotiated RemoteControl session, enter fullscreen
and tap the floating control to allow input. Leaving fullscreen or losing focus revokes this choice.

Host tests and APK inspection do not prove vendor Wi-Fi/USB,
MediaProjection consent, decoder presentation, latency, or stability; those require the exact signed
artifact on real devices.

## Release boundary

`build-apk.sh` is intentionally debug-only. A formal Android release must:

1. provision the stable release keystore described in `sign-release.md`;
2. build `:app:assembleStandardRelease` or the matching Standard App Bundle;
3. inspect the exact signed artifact for package/version/signature, Standard product marker, full
   Rust ABI, DEX/native composition and absence of retired tier markers;
4. bind that exact hash and signer to the single Standard release manifest; and
5. install and exercise the signed artifact on real target devices before any shipping claim.
