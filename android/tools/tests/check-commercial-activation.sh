#!/usr/bin/env bash
set -euo pipefail

ANDROID_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
ROOT="$(cd "$ANDROID_ROOT/.." && pwd)"
cd "$ROOT"
ANDROID_JAR="${SC_ANDROID_ANDROID_JAR:-${ANDROID_HOME:-$HOME/Library/Android/sdk}/platforms/android-35/android.jar}"
STUDIO="${ANDROID_STUDIO:-/Applications/Android Studio.app}"
KOTLINC="${KOTLINC:-$STUDIO/Contents/plugins/Kotlin/kotlinc/bin/kotlinc}"
JAVA_HOME="${JAVA_HOME:-$STUDIO/Contents/jbr/Contents/Home}"
export JAVA_HOME
JAVA="$JAVA_HOME/bin/java"
JSON_JAR="${SC_ANDROID_HOST_JSON_JAR:-$STUDIO/Contents/plugins/grazie/lib/org.json-json.jar}"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/sc-android-commercial.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT

[[ -x "$KOTLINC" && -x "$JAVA" && -f "$JSON_JAR" ]] || {
  echo 'android_commercial_activation_missing_host_toolchain' >&2
  exit 73
}

COMMON=(
  "$ANDROID_ROOT/app/src/main/kotlin/com/superconnect/receiver/CommercialEmailActivationDto.kt"
  "$ANDROID_ROOT/app/src/main/kotlin/com/superconnect/receiver/CommercialDeviceProof.kt"
  "$ANDROID_ROOT/app/src/main/kotlin/com/superconnect/receiver/CommercialActivationContracts.kt"
  "$ANDROID_ROOT/app/src/main/kotlin/com/superconnect/receiver/CommercialActivationStateOwner.kt"
)
STATE_OWNER="${COMMON[3]}"
if rg -n 'private var email: String\?|email = request\.email' "$STATE_OWNER" >/dev/null; then
  echo 'android_commercial_email_owner_retention_detected' >&2
  exit 1
fi
ACCESS_GATE="$ANDROID_ROOT/app/src/main/kotlin/com/superconnect/receiver/CommercialAccessGate.kt"
DIRECT_ACCESS="$ANDROID_ROOT/app/src/main/kotlin/com/superconnect/receiver/CommercialRuntimeDirectAccess.kt"
rg -F '购买/恢复 ¥28 电脑投屏档' "$ACCESS_GATE" >/dev/null
rg -F '购买/恢复 ¥68 四平台互联档' "$ACCESS_GATE" >/dev/null
rg -F 'com.superconnect.commercial.supporter6.v1' "$ACCESS_GATE" >/dev/null
rg -F 'com.superconnect.commercial.all-device66.v1' "$ACCESS_GATE" >/dev/null
rg -F '一次性 ¥28 电脑投屏档 / ¥68 四平台互联档' "$DIRECT_ACCESS" >/dev/null
if rg -n '¥6 支持档|¥66 全设备互联档' "$ACCESS_GATE" "$DIRECT_ACCESS" >/dev/null; then
  echo 'android_commercial_stale_price_copy_detected' >&2
  exit 1
fi

"$KOTLINC" "${COMMON[@]}" \
  "$ANDROID_ROOT/app/src/testFixtures/kotlin/com/superconnect/receiver/CommercialEmailActivationCheck.kt" \
  -include-runtime -d "$TMP/email.jar"
"$JAVA" -jar "$TMP/email.jar"

"$KOTLINC" \
  "$ANDROID_ROOT/app/src/main/kotlin/com/superconnect/receiver/CommercialRuntimeAbi.kt" \
  "$ANDROID_ROOT/app/src/testFixtures/kotlin/com/superconnect/receiver/CommercialRuntimeAbiCheck.kt" \
  -include-runtime -d "$TMP/runtime-abi.jar"
"$JAVA" -jar "$TMP/runtime-abi.jar"

[[ -f "$ANDROID_JAR" ]] || {
  echo 'android_commercial_activation_missing_android_jar' >&2
  exit 73
}
RUNTIME_V2_SOURCES=(
  "$ANDROID_ROOT/app/src/main/kotlin/com/superconnect/receiver/CommercialLicenseServiceWire.kt"
  "$ANDROID_ROOT/app/src/main/kotlin/com/superconnect/receiver/CommercialLicenseServiceClient.kt"
  "$ANDROID_ROOT/app/src/main/kotlin/com/superconnect/receiver/CommercialRuntimeAbi.kt"
  "$ANDROID_ROOT/app/src/main/kotlin/com/superconnect/receiver/CommercialRuntimeConfiguration.kt"
  "$ANDROID_ROOT/app/src/main/kotlin/com/superconnect/receiver/CommercialRuntimeVerifiedLicenseV2.kt"
  "$ANDROID_ROOT/app/src/main/kotlin/com/superconnect/receiver/CommercialRuntimeOutcome.kt"
  "$ANDROID_ROOT/app/src/main/kotlin/com/superconnect/receiver/CommercialRuntimePolicy.kt"
  "$ANDROID_ROOT/app/src/main/kotlin/com/superconnect/receiver/CommercialRuntimeOperationFence.kt"
  "$ANDROID_ROOT/app/src/main/kotlin/com/superconnect/receiver/CommercialRuntimeNative.kt"
  "$ANDROID_ROOT/app/src/main/kotlin/com/superconnect/receiver/CommercialRuntimeAuthorizationOwner.kt"
  "$ANDROID_ROOT/app/src/main/kotlin/com/superconnect/receiver/CommercialGrantStore.kt"
)
"$KOTLINC" -cp "$ANDROID_JAR:$JSON_JAR" \
  "${COMMON[@]}" "${RUNTIME_V2_SOURCES[@]}" \
  "$ANDROID_ROOT/app/src/testFixtures/kotlin/com/superconnect/receiver/CommercialRuntimeV2ConfigurationCheck.kt" \
  "$ANDROID_ROOT/app/src/testFixtures/kotlin/com/superconnect/receiver/CommercialRuntimePolicyCheck.kt" \
  "$ANDROID_ROOT/app/src/testFixtures/kotlin/com/superconnect/receiver/CommercialRuntimeOutcomeCheck.kt" \
  "$ANDROID_ROOT/app/src/testFixtures/kotlin/com/superconnect/receiver/CommercialRuntimeOperationFenceCheck.kt" \
  "$ANDROID_ROOT/app/src/testFixtures/kotlin/com/superconnect/receiver/CommercialGrantStoreDeletionFenceCheck.kt" \
  "$ANDROID_ROOT/app/src/testFixtures/kotlin/com/superconnect/receiver/CommercialRuntimeAuthorizationOwnerCheck.kt" \
  -include-runtime -d "$TMP/runtime-v2.jar"
"$JAVA" -cp "$TMP/runtime-v2.jar:$JSON_JAR:$ANDROID_JAR" \
  com.superconnect.receiver.CommercialRuntimeV2ConfigurationCheckKt
"$JAVA" -cp "$TMP/runtime-v2.jar:$JSON_JAR:$ANDROID_JAR" \
  com.superconnect.receiver.CommercialRuntimePolicyCheckKt
"$JAVA" -cp "$TMP/runtime-v2.jar:$JSON_JAR:$ANDROID_JAR" \
  com.superconnect.receiver.CommercialRuntimeOutcomeCheckKt
"$JAVA" -cp "$TMP/runtime-v2.jar:$JSON_JAR:$ANDROID_JAR" \
  com.superconnect.receiver.CommercialRuntimeOperationFenceCheckKt

"$JAVA" -cp "$TMP/runtime-v2.jar:$JSON_JAR:$ANDROID_JAR" \
  com.superconnect.receiver.CommercialRuntimeAuthorizationOwnerCheckKt


RUNTIME_V2_ANDROID_SOURCES=(
  "$ANDROID_ROOT/app/src/main/kotlin/com/superconnect/receiver/CommercialDeviceKeyStore.kt"
  "$ANDROID_ROOT/app/src/main/kotlin/com/superconnect/receiver/CommercialRuntimeSdk.kt"
  "$ANDROID_ROOT/app/src/main/kotlin/com/superconnect/receiver/CommercialRuntimeDirectAccess.kt"
  "$ANDROID_ROOT/app/src/main/kotlin/com/superconnect/receiver/SuperconnectTheme.kt"
)
"$KOTLINC" -cp "$ANDROID_JAR:$JSON_JAR" "${COMMON[@]}" "${RUNTIME_V2_SOURCES[@]}" "${RUNTIME_V2_ANDROID_SOURCES[@]}" -d "$TMP/runtime-v2-android-main.jar"

"$KOTLINC" "${COMMON[@]}" \
  "$ANDROID_ROOT/app/src/testFixtures/kotlin/com/superconnect/receiver/CommercialAccountDeletionCheck.kt" \
  -include-runtime -d "$TMP/account-delete.jar"
"$JAVA" -jar "$TMP/account-delete.jar"

"$KOTLINC" "${COMMON[@]}" \
  "$ANDROID_ROOT/app/src/main/kotlin/com/superconnect/receiver/CommercialLicenseServiceWire.kt" \
  "$ANDROID_ROOT/app/src/testFixtures/kotlin/com/superconnect/receiver/CommercialLicenseServiceWireCheck.kt" \
  -include-runtime -d "$TMP/wire.jar"
"$JAVA" -jar "$TMP/wire.jar"

"$KOTLINC" \
  "$ANDROID_ROOT/app/src/main/kotlin/com/superconnect/receiver/CommercialEmailActivationDto.kt" \
  "$ANDROID_ROOT/app/src/main/kotlin/com/superconnect/receiver/CommercialDeviceProof.kt" \
  "$ANDROID_ROOT/app/src/testFixtures/kotlin/com/superconnect/receiver/CommercialDeviceProofCheck.kt" \
  -include-runtime -d "$TMP/proof.jar"
"$JAVA" -jar "$TMP/proof.jar"

"$KOTLINC" -cp "$ANDROID_JAR" \
  "${COMMON[@]}" \
  "$ANDROID_ROOT/app/src/main/kotlin/com/superconnect/receiver/CommercialLicenseServiceWire.kt" \
  "$ANDROID_ROOT/app/src/main/kotlin/com/superconnect/receiver/CommercialLicenseServiceClient.kt" \
  "$ANDROID_ROOT/app/src/testFixtures/kotlin/com/superconnect/receiver/CommercialLicenseServiceClientCheck.kt" \
  -include-runtime -d "$TMP/client.jar"
"$JAVA" -jar "$TMP/client.jar"

"$KOTLINC" -cp "$ANDROID_JAR" \
  "${COMMON[@]}" \
  "$ANDROID_ROOT/app/src/main/kotlin/com/superconnect/receiver/CommercialLicenseServiceWire.kt" \
  "$ANDROID_ROOT/app/src/main/kotlin/com/superconnect/receiver/CommercialLicenseServiceClient.kt" \
  "$ANDROID_ROOT/app/src/main/kotlin/com/superconnect/receiver/CommercialGrantToken.kt" \
  "$ANDROID_ROOT/app/src/testFixtures/kotlin/com/superconnect/receiver/CommercialProductionAuthorityCheck.kt" \
  -include-runtime -d "$TMP/production-authority.jar"
"$JAVA" -jar "$TMP/production-authority.jar"

"$KOTLINC" -cp "$ANDROID_JAR" \
  "$ANDROID_ROOT/app/src/main/kotlin/com/superconnect/receiver/CommercialEmailActivationDto.kt" \
  "$ANDROID_ROOT/app/src/main/kotlin/com/superconnect/receiver/CommercialGrantStore.kt" \
  "$ANDROID_ROOT/app/src/testFixtures/kotlin/com/superconnect/receiver/CommercialGrantStoreDeletionFenceCheck.kt" \
  -include-runtime -d "$TMP/grant-fence.jar"
"$JAVA" -cp "$TMP/grant-fence.jar:$ANDROID_JAR" \
  com.superconnect.receiver.CommercialGrantStoreDeletionFenceCheckKt

"$KOTLINC" \
  "$ANDROID_ROOT/app/src/main/kotlin/com/superconnect/receiver/CommercialEmailActivationDto.kt" \
  "$ANDROID_ROOT/app/src/main/kotlin/com/superconnect/receiver/CommercialPurchaseAdapters.kt" \
  "$ANDROID_ROOT/app/src/testFixtures/kotlin/com/superconnect/receiver/CommercialPurchaseAdapterCheck.kt" \
  -include-runtime -d "$TMP/purchase.jar"
"$JAVA" -jar "$TMP/purchase.jar"

"$KOTLINC" \
  "$ANDROID_ROOT/app/src/main/kotlin/com/superconnect/receiver/CommercialEmailActivationDto.kt" \
  "$ANDROID_ROOT/app/src/main/kotlin/com/superconnect/receiver/CommercialPurchaseAdapters.kt" \
  "$ANDROID_ROOT/app/src/main/kotlin/com/superconnect/receiver/CommercialCheckoutCallback.kt" \
  "$ANDROID_ROOT/app/src/main/kotlin/com/superconnect/receiver/AndroidApprovedDirectCheckoutEffect.kt" \
  "$ANDROID_ROOT/app/src/testFixtures/kotlin/com/superconnect/receiver/CommercialCheckoutCallbackCheck.kt" \
  -include-runtime -d "$TMP/callback.jar"
"$JAVA" -jar "$TMP/callback.jar"

"$KOTLINC" \
  "$ANDROID_ROOT/app/src/main/kotlin/com/superconnect/receiver/CommercialEmailActivationDto.kt" \
  "$ANDROID_ROOT/app/src/main/kotlin/com/superconnect/receiver/CommercialPurchaseAdapters.kt" \
  "$ANDROID_ROOT/app/src/main/kotlin/com/superconnect/receiver/CommercialCheckoutCallback.kt" \
  "$ANDROID_ROOT/app/src/main/kotlin/com/superconnect/receiver/AndroidApprovedDirectCheckoutEffect.kt" \
  "$ANDROID_ROOT/app/src/testFixtures/kotlin/com/superconnect/receiver/CommercialPurchaseDeletionBarrierCheck.kt" \
  -include-runtime -d "$TMP/purchase-delete-barrier.jar"
"$JAVA" -jar "$TMP/purchase-delete-barrier.jar"

"$KOTLINC" \
  "$ANDROID_ROOT/app/src/main/kotlin/com/superconnect/receiver/CommercialEmailActivationDto.kt" \
  "$ANDROID_ROOT/app/src/main/kotlin/com/superconnect/receiver/CommercialDeviceProof.kt" \
  "$ANDROID_ROOT/app/src/main/kotlin/com/superconnect/receiver/CommercialLicenseServiceWire.kt" \
  "$ANDROID_ROOT/app/src/main/kotlin/com/superconnect/receiver/CommercialEmailSessionBinding.kt" \
  "$ANDROID_ROOT/app/src/testFixtures/kotlin/com/superconnect/receiver/CommercialEmailSessionBindingCheck.kt" \
  -include-runtime -d "$TMP/email-binding.jar"
"$JAVA" -jar "$TMP/email-binding.jar"

"$KOTLINC" \
  "$ANDROID_ROOT/app/src/main/kotlin/com/superconnect/receiver/CommercialEmailActivationDto.kt" \
  "$ANDROID_ROOT/app/src/main/kotlin/com/superconnect/receiver/CommercialDeviceProof.kt" \
  "$ANDROID_ROOT/app/src/main/kotlin/com/superconnect/receiver/CommercialLicenseServiceWire.kt" \
  "$ANDROID_ROOT/app/src/main/kotlin/com/superconnect/receiver/CommercialEmailSessionBinding.kt" \
  "$ANDROID_ROOT/app/src/main/kotlin/com/superconnect/receiver/CommercialPurchaseAdapters.kt" \
  "$ANDROID_ROOT/app/src/testFixtures/kotlin/com/superconnect/receiver/HuaweiAppGalleryIapBridgeHostStub.kt" \
  "$ANDROID_ROOT/app/src/main/kotlin/com/superconnect/receiver/HuaweiAppGalleryIapEffect.kt" \
  "$ANDROID_ROOT/app/src/testFixtures/kotlin/com/superconnect/receiver/HuaweiAppGalleryIapEffectCheck.kt" \
  -include-runtime -d "$TMP/appgallery-iap.jar"
"$JAVA" -jar "$TMP/appgallery-iap.jar"

echo 'android commercial activation host checks ok'
