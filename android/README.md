# Superconnect — Android Standard

Android builds one product only: `standard`. It uses package
`com.superconnect.receiver`, version `1.0.0` / build `1000003`, and the full portable Rust core.
There is no Free or VIP flavor, package or APK and no local self-grant. AppGallery Store
authorization remains in the Android composition root and Rust SC-LICENSE-v1 verifier. Direct
Runtime authorization uses the pinned Commercial SDK 1.3.0 C ABI and its SC-LICENSE-v2 verifier.

The app can receive a Mac screen over TCP or Wi-Fi, return touch/stylus input, and expose an
explicit source workspace backed by MediaProjection. Product-specific Kotlin and resources live in
`app/src/standard`; shared receiver code stays in `app/src/main`. Frame, input, video metadata,
authentication, admission, session, capability intent, recovery, lifecycle, media ledger, receiver
progress/presentation, and input ownership decisions route through `libsuperconnect_wire.so` and the
same versioned Rust C ABI used by the other platforms.

The Android product is one Standard graph with explicitly separated AppGallery and Direct acquisition
effects. Current one-time prices are CNY 28.00 Supporter and CNY 68.00 all-device; the stable legacy
product IDs containing `supporter6` / `all-device66` and valid historical restore remain unchanged.
AppGallery and compatibility-container deliveries use a non-Direct channel and must never route to
Paddle. The product is not submission-ready until
the purchase adapter, license service, real release signer, exact signed APK, physical-device
install/upgrade evidence and paid Store flight exist.

Account activation is a separate composition-root flow. The six-digit email code creates only a
short-lived account session. AppGallery submits an opaque provider reference through Huawei IAP;
Direct Runtime uses its SDK-owned Hosted flow. AndroidKeyStore P-256 proof binds the installation.
The Store verifier accepts SC-LICENSE-v1; the Direct SDK verifies SC-LICENSE-v2. Missing or invalid
configuration keeps Direct locked. Email, order, price and grant state never enter the casting
protocol or capability profile.

## Modules

- `:protocol` — Kotlin value adapters for the canonical Rust wire ABI.
- `:core-wire` — mandatory arm64 JNI library linked to the full Rust core.
- `:app` — the single Standard receiver/source application.

## Build and test

Where Gradle and the Android SDK are installed:

```bash
./android/gradlew --dependency-verification strict -p android \
  :protocol:test :app:assembleStandardDebug
```

The repository also provides a debug-only convenience wrapper:

```bash
android/build-apk.sh --standard --no-install
# android/superconnect-standard-debug.apk
```

The maintainer-only G1 identity has a separate, explicit debug target. It reuses the exact Standard
receiver/source and Rust/JNI composition, but keeps its existing package, data and signer identity;
it is never a release or public-download artifact:

```bash
android/build-apk.sh --root-debug --no-install
# android/superconnect-root-debug.apk
```

### Opt-in secure-media lab

`app/src/androidTest` contains a separate instrumentation APK, not a production unlock path.
It composes the real receiver Session/TCP/MediaCodec pipeline with an in-memory paired test secret
and a headless EGL Surface consumer. Synthetic senders use known H.264 test-pattern frames; the
Windows real-WGC mode uses actual desktop frames. Both peers authenticate. Every observed presented
ID must have matching receive/submit/output/render facts, and both native observations and valid
Rust progress must reach at least ten frames before `MEDIA_READY`.
This proves emulator/native media behavior, not screen capture consent, physical scanout, latency,
payment or the ordinary application's account/discovery flow.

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
SC_MAC_COMMERCIAL_FFI_LIBRARY_PATH=COMMERCIAL_ARCHIVE_DIRECTORY \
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

### Direct Runtime SDK 1.3

The default wrapper build is AppGallery/Store-only. A Direct debug build uses the current
Commercial SDK 1.3.0 package and an external COMMERCIAL-SDK-C-v1 operator config containing the
SC-LICENSE-v2 trust block. The static config comes from the Android entry in
[config-successor-v2.json](../commercial/sdk/config-successor-v2.json); the app injects its
AndroidKeyStore installation ID and public-key thumbprint when it creates the SDK client.

```bash
SC_COMMERCIAL_RUNTIME_CONFIG_PATH=/path/to/android-direct-sandbox.json \
SC_COMMERCIAL_RUNTIME_SDK_ROOT=/path/to/sdk/android-arm64 \
android/build-apk.sh --direct-apk --no-install
```

A missing or invalid config keeps the Direct app locked; it never falls back to the retired browser
checkout callback. The SDK package is an external input with a pinned source SHA, header, archive and
build metadata. The configuration successor is source-adoption input only. Its
releaseEligibleDirections is empty, so this build does not establish production availability or
release authority.

Direct authorization requires the SDK's locally verified effective capabilities, including
screen_cast.direction.macos.android for the receiver direction. Tier labels, entitledCapabilities
and generic screen_cast do not unlock casting. Android does not yet have an authenticated
peer-platform fact: SC-AUTH-v1 binds peer IDs and nonces, not the HELLO platform field. The Android
Direct path therefore remains locked even when a v2 direction is present, until that identity gap is
resolved through an approved interface. Do not use HELLO platform or role claims as authorization.

AppGallery continues through Huawei IAP and the existing Store composition. The Direct SDK contains
no provider credential or signing secret; Paddle/Resend credentials and licence signing keys remain
server-side.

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

The Android-local commercial boundary fixture is:

```bash
bash android/tools/tests/check-commercial-activation.sh
```

It proves strict account/license DTOs, operation-generation isolation, provider-reference-only
purchase effects and P-256 proof encoding. Provider credentials, AppGallery SDK callbacks, release
signing, and physical-device activation remain external evidence.

## Device bring-up

Wireless uses the `_superconnect._tcp` service after SC-AUTH-v1 pairing. Wired development uses
`adb forward tcp:8888 tcp:8888`; the Mac companion owns the corresponding ADB tunnel. Unknown LAN
peers require explicit approval. Host tests and APK inspection do not prove vendor Wi-Fi/USB,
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
