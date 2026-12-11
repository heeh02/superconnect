#!/usr/bin/env bash
# Toolchain authority: release/TOOLCHAINS.lock.json
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
STUDIO="${ANDROID_STUDIO:-/Applications/Android Studio.app}"
SDK="${ANDROID_HOME:-}"
if [[ -z "$SDK" || ! -d "$SDK" ]]; then
  printf 'android_integration_not_executed: ANDROID_HOME is unavailable\n' >&2
  exit 73
fi

KOTLINC_BIN="${KOTLINC:-$(command -v kotlinc 2>/dev/null || true)}"
[[ -n "$KOTLINC_BIN" ]] || KOTLINC_BIN="$STUDIO/Contents/plugins/Kotlin/kotlinc/bin/kotlinc"
JAVA_HOME_PATH="${JAVA_HOME:-$STUDIO/Contents/jbr/Contents/Home}"
if [[ ! -x "$KOTLINC_BIN" || ! -x "$JAVA_HOME_PATH/bin/java" ]]; then
  printf 'android_integration_not_executed: Android Studio Kotlin/JBR toolchain is unavailable\n' >&2
  exit 73
fi
if [[ ! -x "$ROOT/android/gradlew" ||
      ! -f "$ROOT/android/gradle/verification-metadata.xml" ]]; then
  printf 'android_integration_not_executed: checked-in strict Gradle wrapper is unavailable\n' >&2
  exit 73
fi
if [[ -z "${SC_ANDROID_HOST_JSON_JAR:-}" || ! -f "$SC_ANDROID_HOST_JSON_JAR" ]]; then
  printf 'android_integration_not_executed: SC_ANDROID_HOST_JSON_JAR is unavailable\n' >&2
  exit 73
fi
grep -Fxq '.kotlin/' "$ROOT/android/.gitignore" || {
  printf 'android_integration_failed: transient Kotlin session files are not ignored\n' >&2
  exit 1
}

export KOTLINC="$KOTLINC_BIN"
export JAVA_HOME="$JAVA_HOME_PATH"
export JAVA="$JAVA_HOME_PATH/bin/java"
export JSON_JAR="$SC_ANDROID_HOST_JSON_JAR"
export ANDROID_JAR="$SDK/platforms/android-35/android.jar"

active_gates=(
  check-android-wire-active.sh
  check-android-auth-active.sh
  check-android-admission-active.sh
  check-android-session-active.sh
  check-android-capability-active.sh
  check-android-intent-v2-active.sh
  check-android-listener-active.sh
  check-android-input-ownership-active.sh
  check-android-receiver-progress-active.sh
  check-android-receiver-presentation-active.sh
  check-android-receiver-progress-feedback.sh
  check-android-ui-status.sh
  check-android-standard-source-workspace.sh
  check-android-standard-source-session-active.sh
  check-android-recovery-native-boundary.sh
)
for gate in "${active_gates[@]}"; do
  bash "$ROOT/tools/$gate"
done
bash "$ROOT/android/tools/tests/check-appgallery-composition.sh"
bash "$ROOT/android/tools/tests/check-commercial-activation.sh"
bash "$ROOT/android/tools/tests/check-commercial-runtime-packaging.sh"

"$ROOT/android/gradlew" --no-daemon --no-build-cache --dependency-verification strict \
  -p "$ROOT/android" clean :protocol:test :app:assembleStandardDebug

BUILD_TOOLS="$SDK/build-tools/35.0.0"
if [[ -z "$BUILD_TOOLS" || ! -x "$BUILD_TOOLS/aapt2" || ! -x "$BUILD_TOOLS/dexdump" ]]; then
  printf 'android_integration_not_executed: Android build-tools aapt2/dexdump unavailable\n' >&2
  exit 73
fi
APK="$ROOT/android/app/build/outputs/apk/standard/debug/app-standard-debug.apk"
if [[ ! -f "$APK" ]]; then
  printf 'android_integration_failed: StandardDebug APK missing\n' >&2
  exit 1
fi
SC_ANDROID_AAPT2="$BUILD_TOOLS/aapt2" \
SC_ANDROID_DEXDUMP="$BUILD_TOOLS/dexdump" \
  zsh "$ROOT/tools/check-android-product-compositions.sh" "$APK"

printf 'android_integration_ok apk=%s\n' "$APK"
