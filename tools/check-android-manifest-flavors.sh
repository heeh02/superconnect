#!/bin/zsh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CONTRACT="$ROOT/tools/android_manifest_contract.py"
MAIN="$ROOT/android/app/src/main/AndroidManifest.xml"
TEMP="$(mktemp -d "${TMPDIR:-/tmp}/sc-android-manifests.XXXXXX")"
trap '/usr/bin/find "$TEMP" -depth -delete' EXIT

OVERLAY="$ROOT/android/app/src/standard/AndroidManifest.xml"
[[ -f "$OVERLAY" ]] || { print -u2 -- "android_standard_manifest_overlay_missing: $OVERLAY"; exit 1; }
rg -q 'android:allowBackup="false"' "$MAIN" || {
  print -u2 -- 'android_standard_pairing_state_backup_must_be_disabled'; exit 1
}
python3 "$CONTRACT" merge --main "$MAIN" --overlay "$OVERLAY" \
  --package com.superconnect.receiver --output "$TEMP/standard.xml"

BUILD_SCRIPT="$ROOT/android/build-apk.sh"
GRADLE="$ROOT/android/app/build.gradle.kts"
rg -q ':app:assembleStandardDebug' "$BUILD_SCRIPT" || {
  print -u2 -- 'android_manifest_debug_wrapper_bypasses_gradle_flavor_merge'
  exit 1
}
if rg -q 'android_manifest_contract\.py|aapt2 link|sed .*AndroidManifest' "$BUILD_SCRIPT"; then
  print -u2 -- 'android_manifest_debug_wrapper_restores_parallel_merge_authority'
  exit 1
fi
rg -q 'sourceSets\["main"\]\.manifest\.srcFile\("src/main/AndroidManifest\.xml"\)' "$GRADLE" || {
  print -u2 -- 'android_manifest_gradle_main_source_set_missing'; exit 1
}
rg -q 'sourceSets\["standard"\]\.manifest\.srcFile\("src/standard/AndroidManifest\.xml"\)' "$GRADLE" || {
  print -u2 -- 'android_manifest_gradle_standard_source_set_missing'; exit 1
}
rg -q 'create\("standard"\)' "$GRADLE" || {
  print -u2 -- 'android_manifest_standard_flavor_missing'; exit 1
}
if rg -q 'create\("(free|vip)"\)|applicationIdSuffix' "$GRADLE"; then
  print -u2 -- 'android_manifest_retired_tier_flavor_restored'; exit 1
fi

print -- 'ok: Android main + Standard manifest merge contract'
