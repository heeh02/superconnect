#!/usr/bin/env bash
set -euo pipefail

ROOT="${SC_ANDROID_WIRE_SOURCE_ROOT:-$(cd "$(dirname "$0")/.." && pwd)}"
PROTOCOL="$ROOT/android/protocol"
ORACLE_REL="android/protocol/src/test/kotlin/com/superconnect/protocol/WireCompatibilityOracle.kt"
ORACLE="$ROOT/$ORACLE_REL"

[[ ! -e "$ORACLE" ]] || {
  printf 'android_wire_compatibility_oracle_retained: %s\n' "$ORACLE_REL" >&2
  exit 1
}

oracle_files="$(find "$PROTOCOL/src" -type f -name 'WireCompatibilityOracle.kt' | sort)"
if [[ -n "$oracle_files" ]]; then
  printf 'android_wire_compatibility_oracle_renamed_or_relocated\n%s\n' "$oracle_files" >&2
  exit 1
fi

production_roots=(
  "$PROTOCOL/src/main"
  "$ROOT/android/app/src/main"
  "$ROOT/android/app/src/standard"
)
production_references="$(rg -n --glob '*.kt' '\bWireCompatibilityOracle\b' \
  "$PROTOCOL/src" "${production_roots[@]}" || true)"
if [[ -n "$production_references" ]]; then
  printf 'android_wire_compatibility_oracle_identifier_retained\n%s\n' \
    "$production_references" >&2
  exit 1
fi

declare -a active_calls=(
  'FrameCodec.kt:WireNative.nativeEncodeFrame'
  'FrameCodec.kt:WireNative.nativeDecoderNew'
  'FrameCodec.kt:WireNative.nativeDecoderPush'
  'InputCodec.kt:WireNative.nativeEncodeInput'
  'InputCodec.kt:WireNative.nativeDecodeInput'
  'VideoFrameMeta.kt:WireNative.nativeEncodeVideoMeta'
  'VideoFrameMeta.kt:WireNative.nativeDecodeVideoMeta'
)
for active_call in "${active_calls[@]}"; do
  file="${active_call%%:*}"
  needle="${active_call#*:}"
  if ! rg -Fq "$needle" "$PROTOCOL/src/main/kotlin/com/superconnect/protocol/$file"; then
    printf 'android_wire_product_adapter_not_rust_active: %s\n' "$needle" >&2
    exit 1
  fi
done

gradle_leak="$(rg -n \
  'sourceSets.*main.*(src/test|src/testFixtures|WireCompatibilityOracle)' \
  "$PROTOCOL/build.gradle.kts" || true)"
manual_leak="$(rg -n \
  'WireCompatibilityOracle|protocol/src/(test|testFixtures)' \
  "$ROOT/android/build-apk.sh" || true)"
if [[ -n "$gradle_leak" || -n "$manual_leak" ]]; then
  printf 'android_wire_oracle_in_product_dependency_graph\n%s\n%s\n' \
    "$gradle_leak" "$manual_leak" >&2
  exit 1
fi

printf 'ok: Android wire codecs are Rust-active; Kotlin compatibility oracle is absent\n'
