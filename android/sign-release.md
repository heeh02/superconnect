# Android Standard release signing

Android has one formal product graph: `standard`. Release builds never fall back to the debug key or
to an unsigned artifact.

## Protected local material

The following files are gitignored and must never be pasted into chat, logs, or command arguments:

- `android/release.keystore`
- `android/keystore.properties`

Create and back up a stable key once:

```bash
cd android
keytool -genkeypair -v -keystore release.keystore -alias superconnect \
  -keyalg RSA -keysize 2048 -validity 10000 \
  -dname "CN=Superconnect, O=Superconnect, C=CN"
umask 077
${EDITOR:-vi} keystore.properties
chmod 600 keystore.properties release.keystore
```

`keystore.properties` supplies `storeFile`, `storePassword`, `keyAlias`, and `keyPassword`.
Record the certificate SHA-256 through a trusted channel. Artifact verification compares against an
independently pinned lowercase digest; it must not derive the expected value from the APK being
inspected.

The Gradle `validateReleaseSigning` task rejects missing/partial values, a missing keystore, an
unusable alias and the Android debug identity. Every Standard release graph depends on that task.
Debug builds remain available without release secrets.

## Commands

```bash
# disposable boundary fixtures only
bash android/tools/tests/check-release-signing-boundaries.sh

# debug
./android/gradlew --dependency-verification strict -p android :app:assembleStandardDebug

# The checked-in Gradle 8.9 wrapper is the only formal release entry point.
./android/gradlew --dependency-verification strict -p android :app:assembleStandardRelease

# or the store App Bundle
./android/gradlew --dependency-verification strict -p android :app:bundleStandardRelease
```

`android/build-apk.sh` is intentionally debug-only and rejects `--release`. It is a thin wrapper
around the same strictly verified Gradle Standard debug graph, so there is no second Kotlin/D8 build
authority and it cannot bypass the release signing contract.

Increment `versionCode` and `versionName` for every release. Losing the signing key prevents updates
to existing installs. A signed APK/AAB is still not store proof: final acceptance also requires the
exact artifact inspector, manifest binding, real-device install/upgrade tests, and the applicable
store review, one-time product configuration and server-side purchase verification.

The selected AppGallery upload format for version 1 is the release-signed APK produced above;
AppGallery currently accepts both APK and AAB. Decide in AppGallery Connect whether Huawei App
Signing owns the long-lived distribution key. If enabled, keep a distinct upload key, register its
certificate, and treat the APK downloaded from AppGallery—not the locally uploaded APK—as the final
device artifact because the store re-signs it. Pin both identities separately and never overwrite
release evidence when changing that policy.
