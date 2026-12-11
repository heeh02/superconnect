#!/usr/bin/env bash
set -euo pipefail

ROOT="${SC_ANDROID_SOURCE_ROOT:-$(cd "$(dirname "$0")/.." && pwd)}"
APP="$ROOT/android/app"
ORACLE_REL="android/app/src/testFixtures/kotlin/com/superconnect/receiver/SessionAdmissionCompatibilityOracle.kt"
ADAPTER_REL="android/app/src/main/kotlin/com/superconnect/receiver/SessionAdmission.kt"
ORACLE="$ROOT/$ORACLE_REL"
ADAPTER="$ROOT/$ADAPTER_REL"

[[ ! -e "$ORACLE" ]] || {
  printf 'android_admission_compatibility_oracle_retained: %s\n' "$ORACLE_REL" >&2
  exit 1
}
[[ -f "$ADAPTER" ]] || {
  printf 'android_admission_missing_rust_adapter: %s\n' "$ADAPTER_REL" >&2
  exit 1
}

oracle_files="$(find "$APP/src" -type f \
  -name 'SessionAdmissionCompatibilityOracle.kt' | sort)"
if [[ -n "$oracle_files" ]]; then
  printf 'android_admission_compatibility_oracle_renamed_or_relocated\n' >&2
  printf '%s\n' "$oracle_files" >&2
  exit 1
fi

production_references="$(rg -n --glob '*.kt' \
  '\bSessionAdmissionCompatibilityOracle\b' "$APP/src" || true)"
if [[ -n "$production_references" ]]; then
  printf 'android_admission_compatibility_oracle_identifier_retained\n%s\n' \
    "$production_references" >&2
  exit 1
fi

for native_call in nativeNew nativeApply nativeSnapshot nativeFree; do
  if ! rg -q "AdmissionNative\\.$native_call" "$ADAPTER"; then
    printf 'android_admission_adapter_not_rust_active: %s\n' "$native_call" >&2
    exit 1
  fi
done

gradle_leak="$(rg -n \
  'sourceSets\["(main|standard)"\].*(testFixtures|SessionAdmissionCompatibilityOracle)' \
  "$APP/build.gradle.kts" || true)"
manual_leak="$(rg -n 'testFixtures|SessionAdmissionCompatibilityOracle' \
  "$ROOT/android/build-apk.sh" || true)"
if [[ -n "$gradle_leak" || -n "$manual_leak" ]]; then
  printf 'android_admission_oracle_in_product_dependency_graph\n%s\n%s\n' \
    "$gradle_leak" "$manual_leak" >&2
  exit 1
fi

printf 'ok: Android admission is Rust-active; Kotlin compatibility reducer is absent\n'
