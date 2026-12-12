#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
STUDIO="${ANDROID_STUDIO:-/Applications/Android Studio.app}"
KOTLINC="${KOTLINC:-$STUDIO/Contents/plugins/Kotlin/kotlinc/bin/kotlinc}"
export JAVA_HOME="${JAVA_HOME:-$STUDIO/Contents/jbr/Contents/Home}"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/sc-android-standard-source.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT

MAIN="$ROOT/android/app/src/main/kotlin/com/superconnect/receiver"
STANDARD="$ROOT/android/app/src/standard/kotlin/com/superconnect/receiver"

if rg -n 'Vip|VIP|\bvip\b' "$ROOT/android/app/src/main" \
  "$ROOT/android/app/src/standard" "$ROOT/android/core-wire"; then
  printf 'android_standard_product_retains_vip_identity\n' >&2
  exit 1
fi

SOURCE_COMMON=(
  "$MAIN/SuperconnectTheme.kt"
  "$MAIN/CapabilityIntentV2Types.kt"
  "$MAIN/CapabilityIntentProfileV2Models.kt"
  "$MAIN/ReceiverProgressNative.kt"
  "$STANDARD/ProductPolicy.kt"
  "$STANDARD/StandardSourceReceiverProgress.kt"
  "$STANDARD/StandardSourceWorkspaceState.kt"
  "$STANDARD/StandardSourceDashboardLayout.kt"
)

ANDROID_JAR="${SC_ANDROID_ANDROID_JAR:-${ANDROID_HOME:-$HOME/Library/Android/sdk}/platforms/android-35/android.jar}"
[[ -f "$ANDROID_JAR" ]] || {
  printf 'android_standard_source_discovery_missing_android_jar\n' >&2
  exit 73
}
"$KOTLINC" -cp "$ANDROID_JAR" "${SOURCE_COMMON[@]}" \
  "$MAIN/ReceiverExperienceCopy.kt" "$MAIN/ReceiverDisplayModeContract.generated.kt" \
  "$STANDARD/StandardSourceDashboardStyling.kt" "$STANDARD/StandardSourceDashboardView.kt" \
  "$STANDARD/StandardSourceEndpointInput.kt" "$STANDARD/StandardSourceAddressResolver.kt" \
  "$ROOT/android/app/src/testFixtures/kotlin/com/superconnect/receiver/StandardSourceWorkspaceCheck.kt" \
  -include-runtime -d "$TMP/source-workspace.jar"
"$JAVA_HOME/bin/java" -cp "$TMP/source-workspace.jar:$ANDROID_JAR" \
  com.superconnect.receiver.StandardSourceWorkspaceCheckKt

"$KOTLINC" -cp "$ANDROID_JAR" "${SOURCE_COMMON[@]}" \
  "$STANDARD/StandardSourceReceiverDiscovery.kt" \
  "$ROOT/android/app/src/testFixtures/kotlin/com/superconnect/receiver/StandardSourceReceiverDiscoveryCheck.kt" \
  -include-runtime -d "$TMP/source-discovery.jar"
"$JAVA_HOME/bin/java" -cp "$TMP/source-discovery.jar:$ANDROID_JAR" \
  com.superconnect.receiver.StandardSourceReceiverDiscoveryCheckKt

for standard_source in StandardSourceWorkspaceState.kt StandardSourceDashboardLayout.kt \
  StandardSourceDashboardView.kt StandardWorkspaceChrome.kt StandardProjectionPermissionHandoff.kt \
  StandardSourceReceiverDiscovery.kt; do
  [[ -f "$STANDARD/$standard_source" ]] || { printf 'android_standard_source_missing_file: %s\n' "$standard_source" >&2; exit 1; }
  (( $(wc -l < "$STANDARD/$standard_source") <= 500 )) || {
    printf 'android_standard_source_file_too_large: %s\n' "$standard_source" >&2; exit 1
  }
done

(( $(wc -l < "$MAIN/MainActivity.kt") <= 500 )) || {
  printf 'android_main_activity_too_large\n' >&2; exit 1
}

grep -Fq 'createWorkspaceChromeForRuntime()' "$MAIN/MainActivity.kt"
grep -Fq 'workspaceChrome.attach(root)' "$MAIN/MainActivity.kt"
grep -Fq 'workspaceChrome.consumeBackPress()' "$MAIN/MainActivity.kt"
grep -Fq 'StandardSourceWorkspaceState.initial(ProductPolicy.sourceWorkspaceProfileV2)' \
  "$STANDARD/StandardWorkspaceChrome.kt"
grep -Fq 'sc_view_only_contract_v1:mirror:windowed:view_only:reliable:direct' \
  "$STANDARD/ProductPolicy.kt"
grep -Fq 'StandardInteractionPolicy.ViewOnly' "$STANDARD/StandardSourceWorkspaceState.kt"
grep -Fq 'AndroidStandardSourceReceiverDiscoveryDriver(context, ::log)' \
  "$STANDARD/StandardWorkspaceChrome.kt"
grep -Fq 'receiverDiscovery.setSourceWorkspaceActive(state.workspace == StandardWorkspace.Source)' "$STANDARD/StandardWorkspaceChrome.kt"
grep -Fq 'dashboard = StandardSourceDashboardView(' "$STANDARD/StandardWorkspaceChromeUi.kt"
grep -Fq 'onTargetSelected = callbacks.onTargetSelected' "$STANDARD/StandardWorkspaceChromeUi.kt"
grep -Fq 'receiverDiscovery.close()' "$STANDARD/StandardWorkspaceChrome.kt"
grep -Fq 'workspaceChrome.close(finishing = isFinishing)' "$MAIN/MainActivity.kt"
grep -Fq '当前仅支持查看，不会请求或启用远程控制。' \
  "$STANDARD/StandardSourceDashboardView.kt"

if rg -n '"[^"]*(VIP|Free)[^"]*"|VIP-only|Free (DEX|native|source|product)' \
  "$ROOT/android/app/src/standard"; then
  printf 'android_standard_product_tier_vocabulary_present\n' >&2
  exit 1
fi

if rg -n 'requestPermissions|MediaProjectionManager|getMediaProjection|startActivityForResult|startForegroundService' \
  "$STANDARD/StandardSourceWorkspaceState.kt" "$STANDARD/StandardSourceDashboardView.kt"; then
  printf 'android_standard_source_value_or_view_starts_permission_or_capture\n' >&2
  exit 1
fi
grep -Fq 'state.canRequestProjection' "$STANDARD/StandardWorkspaceChrome.kt"
grep -Fq 'activity.startActivityForResult(manager.createScreenCaptureIntent()' \
  "$STANDARD/StandardWorkspaceChrome.kt"
grep -Fq 'StandardProjectionPermissionHandoff.publish(owner, target)' "$STANDARD/StandardWorkspaceChrome.kt"
grep -Fq 'StandardProjectionPermissionHandoff.current()?.let' "$STANDARD/StandardWorkspaceChrome.kt"
grep -Fq 'StandardProjectionPermissionHandoff.consumeResult(requestId)' "$STANDARD/StandardWorkspaceChrome.kt"
grep -Fq '!StandardProjectionPermissionHandoff.hasCurrent()' "$STANDARD/StandardWorkspaceChrome.kt"
grep -Fq 'val endpoint = standardSourceEndpointFromInput(host, port)' "$STANDARD/StandardWorkspaceChrome.kt"
endpoint_line="$(grep -nF 'val endpoint = standardSourceEndpointFromInput(host, port)' \
  "$STANDARD/StandardWorkspaceChrome.kt" | cut -d: -f1)"
disconnect_line="$(grep -nF 'disconnectSource(resetControlConsent = false)' "$STANDARD/StandardWorkspaceChrome.kt" | \
  awk -F: -v start="$endpoint_line" '$1 > start { print $1; exit }')"
[[ -n "$endpoint_line" && -n "$disconnect_line" && "$endpoint_line" -lt "$disconnect_line" ]] || {
  printf 'android_standard_source_invalid_target_replaces_live_owner\n' >&2
  exit 1
}
grep -Fq 'StandardMediaProjectionService.stop(context, reason)' "$STANDARD/StandardWorkspaceChrome.kt"
grep -Fq 'override fun onActivityStop() = Unit' "$STANDARD/StandardWorkspaceChrome.kt"
if rg -n '离开即停止|离开页面会立即停止' "$STANDARD/StandardSourceDashboardView.kt"; then
  printf 'android_standard_source_dashboard_claims_activity_stop_ends_fgs\n' >&2
  exit 1
fi

[[ ! -e "$ROOT/android/app/src/free" ]] || {
  printf 'android_standard_source_retired_free_root_restored\n' >&2; exit 1
}
printf 'ok: Android Standard source workspace requests projection only after an explicit Ready-state click\n'
