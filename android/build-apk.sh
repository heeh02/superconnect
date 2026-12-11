#!/bin/zsh
# Build one developer-only Android Standard or maintainer-only root debug APK through Gradle.
# Formal release artifacts use the same graph with assembleStandardRelease and protected signing.
# Usage: android/build-apk.sh [--standard|--direct-apk|--root-debug] [--no-install]
# Direct Runtime config: SC_COMMERCIAL_RUNTIME_CONFIG_PATH=/path/config.json
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
TOOLCHAIN_LOCK="$ROOT/release/TOOLCHAINS.lock.json"
[[ -f "$TOOLCHAIN_LOCK" && ! -L "$TOOLCHAIN_LOCK" ]] || {
  print -u2 -- 'android_toolchain_lock_missing_or_unsafe'; exit 1
}

INSTALL=1
PURCHASE_CHANNEL=appgallery-store
BUILD_KIND=standard
while [[ "$#" -gt 0 ]]; do
  case "$1" in
    --standard)
      [[ "$BUILD_KIND" == standard ]] || {
        print -u2 -- 'android_debug_build_kind_conflict'; exit 64
      }
      shift
      ;;
    --direct-apk)
      [[ "$BUILD_KIND" == standard ]] || {
        print -u2 -- 'android_root_debug_cannot_use_direct_checkout'; exit 64
      }
      PURCHASE_CHANNEL=approved-direct-apk; shift
      ;;
    --root-debug)
      [[ "$PURCHASE_CHANNEL" == appgallery-store ]] || {
        print -u2 -- 'android_root_debug_cannot_use_direct_checkout'; exit 64
      }
      BUILD_KIND=root; shift
      ;;
    --release)
      print -u2 -- 'android_manual_release_retired: use ./android/gradlew assembleStandardRelease'
      exit 64
      ;;
    --no-install) INSTALL=0; shift ;;
    -h|--help)
      print -- 'usage: android/build-apk.sh [--standard|--direct-apk|--root-debug] [--no-install]'
      exit 0
      ;;
    *) print -u2 -- "unknown argument: $1"; exit 64 ;;
  esac
done

if [[ "$BUILD_KIND" == root ]]; then
  for variable in SC_COMMERCIAL_SERVICE_ORIGIN SC_COMMERCIAL_LICENSE_ISSUER \
    SC_COMMERCIAL_LICENSE_PUBLIC_KEY SC_COMMERCIAL_RUNTIME_CONFIG_PATH \
    SC_COMMERCIAL_RUNTIME_SDK_ROOT; do
    [[ -z "${(P)variable:-}" ]] || {
      print -u2 -- 'android_root_debug_rejects_commercial_configuration'; exit 64
    }
  done
fi

SDK="${ANDROID_HOME:-${HOME:?}/Library/Android/sdk}"
STUDIO="/Applications/Android Studio.app/Contents"
export ANDROID_HOME="$SDK"
export JAVA_HOME="${JAVA_HOME:-$STUDIO/jbr/Contents/Home}"

GRADLEW="$HERE/gradlew"
BT="$SDK/build-tools/35.0.0"
AJAR="$SDK/platforms/android-35/android.jar"
ADB="$SDK/platform-tools/adb"
NDK="$SDK/ndk/27.2.12479018"
CMAKE="$SDK/cmake/3.22.1/bin/cmake"
for file in "$GRADLEW" "$JAVA_HOME/bin/java" "$AJAR" "$BT/aapt2" "$BT/apksigner" \
  "$ADB" "$CMAKE" "$NDK/build/cmake/android.toolchain.cmake"; do
  [[ -e "$file" ]] || { print -u2 -- "missing tool: $file"; exit 1; }
done

python3 "$ROOT/tools/check-toolchain-lock.py"
"$ROOT/tools/check-android-product-policy.sh"
"$ROOT/tools/check-android-standard-source-workspace.sh"
"$ROOT/tools/check-android-mac-view-only-contract.sh"
"$ROOT/tools/check-android-manifest-flavors.sh"

print -- "SDK=$SDK build-tools=35.0.0 platform=android-35 ndk=27.2.12479018 cmake=3.22.1"
commercial_args=()
if [[ -n "${SC_COMMERCIAL_SERVICE_ORIGIN:-}" ]]; then
  [[ "${SC_COMMERCIAL_ENVIRONMENT:-}" == staging ]] || {
    print -u2 -- 'android_debug_commercial_configuration_requires_staging'; exit 1
  }
  commercial_args+=("-PscCommercialEnvironment=staging")
fi
for pair in \
  scCommercialServiceOrigin:SC_COMMERCIAL_SERVICE_ORIGIN \
  scCommercialLicenseIssuer:SC_COMMERCIAL_LICENSE_ISSUER \
  scCommercialLicensePublicKey:SC_COMMERCIAL_LICENSE_PUBLIC_KEY; do
  property="${pair%%:*}"; variable="${pair##*:}"; value="${(P)variable:-}"
  [[ -z "$value" ]] || commercial_args+=("-P${property}=${value}")
done
if [[ -n "${SC_COMMERCIAL_RUNTIME_CONFIG_PATH:-}" ]]; then
  [[ "$PURCHASE_CHANNEL" == "approved-direct-apk" ]] || {
    print -u2 -- 'android_runtime_config_requires_direct_apk'; exit 1
  }
  commercial_args+=("-PscCommercialRuntimeConfig=${SC_COMMERCIAL_RUNTIME_CONFIG_PATH}")
fi
if [[ -n "${SC_COMMERCIAL_RUNTIME_SDK_ROOT:-}" ]]; then
  commercial_args+=("-PscCommercialRuntimeSdkRoot=${SC_COMMERCIAL_RUNTIME_SDK_ROOT}")
fi

if [[ "$BUILD_KIND" == root ]]; then
  GRADLE_TASK=:app:assembleRootDebug
  GRADLE_APK="$HERE/app/build/outputs/apk/root/debug/app-root-debug.apk"
  APK="$HERE/superconnect-root-debug.apk"
  EXPECTED_PACKAGE=com.superconnect.receiver.root
  EXPECTED_VERSION_CODE=1000003
  EXPECTED_VERSION_NAME=1.0.0-root
  EXPECTED_LABEL=superconnect_root
  # The existing d940 root app and preserved pair/grant data use this 5070 debug signer. A changed
  # certificate is a different install identity and must fail before the artifact is renamed.
  EXPECTED_SIGNER_SHA256=80f866d2614df189d01433c2d2229d3e1f4db158e7319d1e2b28784ff5ea623c
else
  GRADLE_TASK=:app:assembleStandardDebug
  GRADLE_APK="$HERE/app/build/outputs/apk/standard/debug/app-standard-debug.apk"
  APK="$HERE/superconnect-standard-debug.apk"
  EXPECTED_PACKAGE=com.superconnect.receiver
  EXPECTED_VERSION_CODE=1000003
  EXPECTED_VERSION_NAME=1.0.0
  EXPECTED_LABEL=Superconnect
  EXPECTED_SIGNER_SHA256="${SC_ANDROID_EXPECTED_SIGNER_SHA256:-}"
fi

"$GRADLEW" --no-daemon --dependency-verification strict -p "$HERE" \
  -PscPurchaseChannel="$PURCHASE_CHANNEL" \
  "${commercial_args[@]}" \
  "$GRADLE_TASK"

[[ -s "$GRADLE_APK" ]] || {
  print -u2 -- "missing Gradle $BUILD_KIND debug APK: $GRADLE_APK"; exit 1
}

# Inspect the Gradle output in place. The friendly output name is created only after the embedded
# application identity, native/Core composition and signer all match this explicit build target.
ACTUAL_PACKAGE="$("$BT/aapt2" dump packagename "$GRADLE_APK")"
[[ "$ACTUAL_PACKAGE" == "$EXPECTED_PACKAGE" ]] || {
  print -u2 -- "android_debug_wrong_package: expected=$EXPECTED_PACKAGE actual=$ACTUAL_PACKAGE"; exit 1
}
BADGING="$("$BT/aapt2" dump badging "$GRADLE_APK")"
grep -Fq \
  "package: name='$EXPECTED_PACKAGE' versionCode='$EXPECTED_VERSION_CODE' versionName='$EXPECTED_VERSION_NAME'" \
  <<< "$BADGING" || {
  print -u2 -- 'android_debug_wrong_package_version'; exit 1
}
grep -Fqx "application-label:'$EXPECTED_LABEL'" <<< "$BADGING" || {
  print -u2 -- 'android_debug_wrong_application_label'; exit 1
}
NATIVE_COUNT="$(unzip -Z1 "$GRADLE_APK" | /usr/bin/awk \
  '$0 == "lib/arm64-v8a/libsuperconnect_wire.so" { count += 1 } END { print count + 0 }')"
[[ "$NATIVE_COUNT" == 1 ]] || {
  print -u2 -- "android_debug_wrong_native_member_count: $NATIVE_COUNT"; exit 1
}

if [[ "$BUILD_KIND" == standard ]]; then
  SC_ANDROID_AAPT2="$BT/aapt2" "$ROOT/tools/check-android-product-compositions.sh" "$GRADLE_APK"
else
  # The maintained composition checker is Standard-named and its final manifest assertion expects
  # the public package. Root deliberately reuses the same DEX/JNI/Core closure, so run those checks
  # without relabelling it Standard; the root package/version/label are checked independently above.
  SC_ANDROID_AAPT2= "$ROOT/tools/check-android-product-compositions.sh" "$GRADLE_APK"
fi

SIGNATURE="$("$BT/apksigner" verify --verbose --print-certs "$GRADLE_APK")"
grep -Fqx \
  'Verified using v2 scheme (APK Signature Scheme v2): true' <<< "$SIGNATURE" || {
  print -u2 -- 'android_debug_v2_signature_missing'; exit 1
}
grep -Fqx 'Number of signers: 1' <<< "$SIGNATURE" || {
  print -u2 -- 'android_debug_signer_count_mismatch'; exit 1
}
SIGNER_SHA256="$(print -r -- "$SIGNATURE" | /usr/bin/awk -F': ' \
  '/Signer #1 certificate SHA-256 digest:/ { print $2 }')"
print -r -- "$SIGNER_SHA256" | grep -Eq '^[0-9a-f]{64}$' || {
  print -u2 -- 'android_debug_signer_digest_missing'; exit 1
}
if [[ -n "$EXPECTED_SIGNER_SHA256" && "$SIGNER_SHA256" != "$EXPECTED_SIGNER_SHA256" ]]; then
  print -u2 -- \
    "android_debug_wrong_signer: expected=$EXPECTED_SIGNER_SHA256 actual=$SIGNER_SHA256"
  exit 1
fi
NATIVE_SHA256="$(unzip -p "$GRADLE_APK" lib/arm64-v8a/libsuperconnect_wire.so | \
  shasum -a 256 | /usr/bin/awk '{ print $1 }')"
print -r -- "$NATIVE_SHA256" | grep -Eq '^[0-9a-f]{64}$' || {
  print -u2 -- 'android_debug_native_digest_missing'; exit 1
}
print -- "verified $BUILD_KIND debug package=$ACTUAL_PACKAGE version=$EXPECTED_VERSION_NAME signer=$SIGNER_SHA256 native=$NATIVE_SHA256"

cp -f "$GRADLE_APK" "$APK"
print -- "built Gradle-backed $BUILD_KIND debug $APK"

if [[ "$INSTALL" -eq 1 ]]; then
  print -- 'adb install (approve Install via USB if prompted)'
  "$ADB" install -r "$APK"
fi
