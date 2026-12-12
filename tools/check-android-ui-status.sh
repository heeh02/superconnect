#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
STUDIO="${ANDROID_STUDIO:-/Applications/Android Studio.app}"
KOTLINC="${KOTLINC:-$STUDIO/Contents/plugins/Kotlin/kotlinc/bin/kotlinc}"
export JAVA_HOME="${JAVA_HOME:-$STUDIO/Contents/jbr/Contents/Home}"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/sc-android-ui-status.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT

for retired in ReceiverUiStatusCompatibilityOracle.kt ReceiverUiStatusCheck.kt; do
  [[ ! -e "$ROOT/android/app/src/testFixtures/kotlin/com/superconnect/receiver/$retired" ]] ||
    { printf 'android_receiver_ui_status_oracle_retained: %s\n' "$retired" >&2; exit 1; }
done
! rg -q '\b(LegacyReceiverUiStatus|LegacyReceiverUiPhase)\b' "$ROOT/android/app/src" ||
  { printf 'android_receiver_ui_status_oracle_identifier_retained\n' >&2; exit 1; }

"$KOTLINC" \
  "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/ReceiverProgressNative.kt" \
  "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/ReceiverProgressRuntime.kt" \
  "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/ReceiverPresentationNative.kt" \
  "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/ReceiverPresentationRuntime.kt" \
  "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/ReceiverPresentationCopy.kt" \
  "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/ReceiverSessionInspector.kt" \
  "$ROOT/android/app/src/testFixtures/kotlin/com/superconnect/receiver/ReceiverSessionInspectorCheck.kt" \
  -include-runtime -d "$TMP/inspector.jar"
"$JAVA_HOME/bin/java" -jar "$TMP/inspector.jar"

"$KOTLINC" \
  "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/SuperconnectTheme.kt" \
  "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/ReceiverDisplayModeContract.generated.kt" \
  "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/ReceiverChromeLayout.kt" \
  "$ROOT/android/app/src/testFixtures/kotlin/com/superconnect/receiver/ReceiverChromeLayoutCheck.kt" \
  -include-runtime -d "$TMP/chrome-layout.jar"
"$JAVA_HOME/bin/java" -jar "$TMP/chrome-layout.jar"

"$KOTLINC" \
  "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/ReceiverFullscreenChromePolicy.kt" \
  "$ROOT/android/app/src/testFixtures/kotlin/com/superconnect/receiver/ReceiverFullscreenChromePolicyCheck.kt" \
  -include-runtime -d "$TMP/fullscreen-chrome-policy.jar"
"$JAVA_HOME/bin/java" -jar "$TMP/fullscreen-chrome-policy.jar"

if rg -q 'AndroidProductFeatures|ProductPolicy|\bfree\b|\bvip\b' \
  "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/ReceiverChromeLayout.kt"; then
  printf 'android_receiver_chrome_layout_infers_product_capability\n' >&2
  exit 1
fi

if rg -q 'status\.contains|lastStatus\.contains|copy\.contains' \
  "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/MainActivity.kt" \
  "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/ReceiverWindowController.kt"; then
  printf 'android_ui_status_string_drives_behavior\n' >&2
  exit 1
fi
grep -Fq 'workspaceChrome.setReceiverFullscreen(receiverChromeVisible && chrome.immersive)' \
  "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/ReceiverDisplayModeController.kt"
grep -Fq 'receiverWorkspaceSwitcherVisible(' \
  "$ROOT/android/app/src/standard/kotlin/com/superconnect/receiver/StandardWorkspaceChromeUi.kt"
grep -Fq 'text = "退出全屏  ‹"' \
  "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/ReceiverDisplayChrome.kt"
grep -Fq 'actionButton("进入全屏协作"' \
  "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/ReceiverDisplayChrome.kt"
grep -Fq 'text = "无线连接 / 设置"' \
  "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/ReceiverDisplayChrome.kt"
grep -Fq 'appliedChrome == chrome' \
  "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/ReceiverDisplayModeController.kt"
grep -Fq '((ReceiverPresentationFact) -> Unit)' \
  "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/ReceiverSessionHost.kt"
grep -Fq 'SystemClock.elapsedRealtime()' \
  "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/ReceiverSessionInspectorView.kt"
grep -Fq 'removeCallbacks(refresh)' \
  "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/ReceiverSessionInspectorView.kt"
grep -Fq 'override fun onWindowVisibilityChanged' \
  "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/ReceiverSessionInspectorView.kt"
grep -Fq 'const val REFRESH_INTERVAL_MS = 250L' \
  "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/ReceiverSessionInspectorView.kt"
grep -Fq 'presented = evidence.countCopy(4)' \
  "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/ReceiverSessionInspector.kt"
if rg -q 'Date\(|currentTimeMillis|Timer\(' \
  "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/ReceiverSessionInspector"*.kt; then
  printf 'android_session_inspector_uses_wall_clock_or_timer\n' >&2
  exit 1
fi
printf 'ok: Android receiver UI consumes typed phases and shared responsive chrome\n'
