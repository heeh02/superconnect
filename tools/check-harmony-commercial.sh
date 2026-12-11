#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BRIDGE_DIR="$ROOT/harmony/entry/src/main/cpp"
commercial_gate="$ROOT/harmony/entry/src/main/ets/commercial/CommercialAccessGate.ets"
commercial_iap="$ROOT/harmony/entry/src/main/ets/commercial/AppGalleryIapEffect.ets"
commercial_purchase="$ROOT/harmony/entry/src/main/ets/commercial/AppGalleryPurchaseCoordinator.ets"
commercial_transport="$ROOT/harmony/entry/src/main/ets/commercial/CommercialStoreReferenceTransport.ets"
commercial_grant="$ROOT/harmony/entry/src/main/ets/commercial/CommercialGrantVerifier.ets"
commercial_device_key="$ROOT/harmony/entry/src/main/ets/commercial/CommercialDeviceKey.ets"
commercial_cache="$ROOT/harmony/entry/src/main/ets/commercial/CommercialGrantCache.ets"
commercial_runtime="$ROOT/harmony/entry/src/main/ets/commercial/CommercialAccessRuntime.ets"
commercial_proof="$ROOT/harmony/entry/src/main/ets/commercial/CommercialDeviceProof.ets"
commercial_wire="$ROOT/harmony/entry/src/main/ets/commercial/CommercialLicenseServiceWire.ets"
commercial_license_transport="$ROOT/harmony/entry/src/main/ets/commercial/CommercialLicenseTransport.ets"
commercial_exchange="$ROOT/harmony/entry/src/main/ets/commercial/CommercialLicenseExchange.ets"
commercial_deletion="$ROOT/harmony/entry/src/main/ets/commercial/CommercialAccountDeletionTransport.ets"
commercial_deletion_fence="$ROOT/harmony/entry/src/main/ets/commercial/CommercialDeletionFence.ets"
commercial_napi="$BRIDGE_DIR/CommercialGrantNapi.cpp"

for required in 'ProductType.NONCONSUMABLE' 'createPurchase' 'PurchaseQueryType.CURRENT_ENTITLEMENT' \
  'PurchaseQueryType.UNFINISHED' 'finishPurchase' 'developerPayload: applicationUserName' \
  'applicationUserName: applicationUserName'; do
  if ! grep -Fq "$required" "$commercial_iap"; then
    printf 'harmony_appgallery_iap_contract_missing: %s\n' "$required" >&2; exit 1
  fi
done
for required in '/v1/account/delete' '{"confirm":true}' 'maxRedirects: 0' \
  'response.responseCode) !== 204' 'response.result.length !== 0'; do
  if ! grep -Fq "$required" "$commercial_deletion"; then
    printf 'harmony_account_deletion_transport_missing: %s\n' "$required" >&2; exit 1
  fi
done
for required in 'SC-HARMONY-ACCOUNT-DELETED-v1' 'asset.Accessibility.DEVICE_FIRST_UNLOCKED' \
  'await this.deletionFence.isSet()' 'await this.deletionFence.clear()' \
  'await this.runtime.markAccountDeleted()'; do
  if ! grep -Fq "$required" "$commercial_deletion_fence" "$commercial_runtime" "$commercial_gate"; then
    printf 'harmony_account_deletion_fence_missing: %s\n' "$required" >&2; exit 1
  fi
done
for required in 'await this.server.verify(reference)' 'await this.effect.finish(reference)' \
  'onSignedGrantRefreshRequired' 'AppGalleryProductKind.NonConsumable'; do
  if ! grep -Fq "$required" "$commercial_purchase"; then
    printf 'harmony_appgallery_purchase_ordering_missing: %s\n' "$required" >&2; exit 1
  fi
done
for required in '/v1\/store\/verify' "application: 'harmonyos'" \
  'purchaseOrderId: reference.purchaseOrderId' 'purchaseToken: reference.purchaseToken' \
  'maxRedirects: 0' \
  'CommercialStoreReferenceTransport.keyCount'; do
  if ! grep -Fq "$required" "$commercial_transport"; then
    printf 'harmony_appgallery_store_transport_missing: %s\n' "$required" >&2; exit 1
  fi
done
if grep -Eq 'return true|commercialAuthorized[[:space:]]*=[[:space:]]*true' \
  "$commercial_gate" "$commercial_iap" "$commercial_purchase" "$commercial_transport" \
  "$commercial_grant" "$commercial_device_key" "$commercial_cache" "$commercial_runtime" \
  "$commercial_proof" "$commercial_wire" "$commercial_license_transport" "$commercial_exchange"; then
  printf 'harmony_appgallery_local_grant_present\n' >&2; exit 1
fi
for required in 'sc.commercialGrantVerify(' 'com.superconnect.harmony' \
  'token.fill(0)' 'commercial_grant_rejected'; do
  if ! grep -Fq "$required" "$commercial_grant"; then
    printf 'harmony_commercial_grant_verifier_missing: %s\n' "$required" >&2; exit 1
  fi
done
for required in 'SC-DEVICE-PROOF-v1' 'writeU64' 'message.fill(0)' \
  'HarmonyDeviceProofOperation.Refresh'; do
  if ! grep -Fq "$required" "$commercial_proof"; then
    printf 'harmony_commercial_device_proof_missing: %s\n' "$required" >&2; exit 1
  fi
done
for required in 'SC-LICENSE-HTTP-v1' 'keyCount(raw, key)' \
  'deviceKeyThumbprintBase64URL' 'authenticatedServerTimeUnixSeconds'; do
  if ! grep -Fq "$required" "$commercial_wire"; then
    printf 'harmony_commercial_license_wire_missing: %s\n' "$required" >&2; exit 1
  fi
done
for required in '/v1/device/challenge' '/v1/device/enroll' '/v1/grants/refresh' \
  'maxRedirects: 0' 'authorizationHeaders('; do
  if ! grep -Fq "$required" "$commercial_license_transport"; then
    printf 'harmony_commercial_license_transport_missing: %s\n' "$required" >&2; exit 1
  fi
done
for required in 'await exchange.enroll()' 'await exchange.refresh(now)' \
  'nextRefreshId()' 'requestId !== this.refreshId'; do
  if ! grep -Fq "$required" "$commercial_gate"; then
    printf 'harmony_commercial_license_composition_missing: %s\n' "$required" >&2; exit 1
  fi
done
for required in 'huks.generateKeyItem' 'huks.exportKeyItem' 'huks.initSession' \
  'huks.finishSession' 'HUKS_KEY_PURPOSE_SIGN' 'HUKS_DIGEST_SHA256'; do
  if ! grep -Fq "$required" "$commercial_device_key"; then
    printf 'harmony_commercial_huks_key_missing: %s\n' "$required" >&2; exit 1
  fi
done
for required in 'asset.Accessibility.DEVICE_FIRST_UNLOCKED' \
  'lastTrustedServerUnixSeconds: trusted' 'deviceThumbprintSHA256' 'secret.fill(0)'; do
  if ! grep -Fq "$required" "$commercial_cache"; then
    printf 'harmony_commercial_grant_cache_missing: %s\n' "$required" >&2; exit 1
  fi
done
for required in 'new HarmonyCommercialAccessRuntime(null)' \
  'Math.max(' 'CommercialGrantVerifier.verify(' 'await this.cache.remove()'; do
  if ! grep -Fq "$required" "$commercial_gate" "$commercial_runtime"; then
    printf 'harmony_commercial_access_runtime_missing: %s\n' "$required" >&2; exit 1
  fi
done
for required in 'sc_commercial_grant_verify_v1(' 'RegisterCommercialGrantNapi' \
  'commercialGrantVerify' 'SecureZero(&verified'; do
  if ! grep -Fq "$required" "$commercial_napi" "$BRIDGE_DIR/napi_init.cpp"; then
    printf 'harmony_commercial_grant_napi_missing: %s\n' "$required" >&2; exit 1
  fi
done
for required in 'CommercialGrantNapi.cpp' 'sc_commercial_grant_verify_v1'; do
  if ! grep -Fq "$required" "$BRIDGE_DIR/CMakeLists.txt"; then
    printf 'harmony_commercial_native_product_route_missing: %s\n' "$required" >&2; exit 1
  fi
done

node --experimental-transform-types --no-warnings \
  "$ROOT/harmony/entry/src/test/HarmonyAppGalleryPurchaseFixture.mjs"
node --experimental-transform-types --no-warnings \
  "$ROOT/harmony/entry/src/test/HarmonyCommercialActivationControllerFixture.mjs"
node --experimental-transform-types --no-warnings \
  "$ROOT/harmony/entry/src/test/HarmonyEmailActivationFixture.mjs"
node --experimental-transform-types --no-warnings \
  "$ROOT/harmony/entry/src/test/HarmonyEmailActivationTransportFixture.mjs"
node --experimental-transform-types --no-warnings \
  "$ROOT/harmony/entry/src/test/HarmonyEmailGuiCapabilityRedFixture.mjs"
node --experimental-transform-types --no-warnings \
  "$ROOT/harmony/entry/src/test/HarmonyAccountDeletionFixture.mjs"
node --experimental-transform-types --no-warnings \
  "$ROOT/harmony/entry/src/test/HarmonyAccountDeletionFenceFixture.mjs"
node --experimental-transform-types --no-warnings \
  "$ROOT/harmony/entry/src/test/HarmonyAccountDeletionCoordinationFixture.mjs"
node --experimental-transform-types --no-warnings \
  "$ROOT/harmony/entry/src/test/HarmonyCommercialProductionCompositionFixture.mjs"
node --experimental-transform-types --no-warnings \
  "$ROOT/harmony/entry/src/test/HarmonySourceGrantGateFixture.mjs"
node --experimental-transform-types --no-warnings \
  "$ROOT/harmony/entry/src/test/AuthorizationTeardownFixture.mjs"
printf 'harmony_commercial_host_ok\n'
