#!/usr/bin/env bash
set -euo pipefail

ANDROID_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
COMPOSITION="$ANDROID_ROOT/app/src/main/kotlin/com/superconnect/receiver/AndroidCommercialComposition.kt"
GRADLE="$ANDROID_ROOT/app/build.gradle.kts"
MANIFEST="$ANDROID_ROOT/app/src/main/AndroidManifest.xml"

# AppGallery keeps its Store effect. Direct selects the SDK Runtime and cannot fall back to the
# retired checkout callback when its Runtime config is absent.
rg -n --fixed-strings 'AppGalleryPurchaseAdapter' "$COMPOSITION" >/dev/null || {
  echo 'android_appgallery_composition_store_adapter_missing' >&2
  exit 1
}
rg -n --fixed-strings 'HuaweiAppGalleryIapEffect' "$COMPOSITION" >/dev/null || {
  echo 'android_appgallery_composition_iap_effect_missing' >&2
  exit 1
}
rg -n 'storeAdapter\s*=' "$COMPOSITION" >/dev/null || {
  echo 'android_appgallery_composition_store_adapter_not_injected' >&2
  exit 1
}
rg -n --fixed-strings \
  'appGalleryEffect = if (purchaseChannel == CommercialPurchaseChannel.AppGalleryStore)' \
  "$COMPOSITION" >/dev/null || {
  echo 'android_appgallery_effect_not_channel_scoped' >&2
  exit 1
}
rg -n --fixed-strings 'CommercialRuntimeConfiguration.fromAssets(activity)' "$COMPOSITION" >/dev/null || {
  echo 'android_direct_runtime_config_not_loaded' >&2
  exit 1
}
rg -n --fixed-strings 'CommercialRuntimeSelection.Locked -> CommercialRuntimeDirectAccess(' "$COMPOSITION" >/dev/null || {
  echo 'android_direct_missing_config_not_locked' >&2
  exit 1
}
if rg -n --fixed-strings 'directCheckoutAdapter' "$COMPOSITION" >/dev/null ||
   rg -n --fixed-strings 'directCheckoutEffect' "$COMPOSITION" >/dev/null; then
  echo 'android_direct_retired_checkout_callback_selected' >&2
  exit 1
fi
rg -n --fixed-strings 'configuredPurchaseChannel in setOf("appgallery-store", "approved-direct-apk")' "$GRADLE" >/dev/null || {
  echo 'android_direct_channel_selection_missing' >&2
  exit 1
}
rg -n --fixed-strings 'val configuredCheckoutScheme = "sc-store-no-external-checkout"' "$GRADLE" >/dev/null || {
  echo 'android_external_checkout_scheme_not_disabled' >&2
  exit 1
}
rg -n --fixed-strings 'android:scheme="${sc_checkout_scheme}"' "$MANIFEST" >/dev/null || {
  echo 'android_checkout_scheme_manifest_placeholder_missing' >&2
  exit 1
}

echo 'android AppGallery and Direct Runtime compositions are isolated'
