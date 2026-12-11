#!/usr/bin/env bash
set -euo pipefail

ANDROID_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
VALIDATOR="$ANDROID_ROOT/tools/ReleaseSigningValidator.java"
BUILD_FILE="$ANDROID_ROOT/app/build.gradle.kts"
MANUAL_BUILDER="$ANDROID_ROOT/build-apk.sh"
JAVA_BIN="${JAVA_HOME:-}/bin/java"
KEYTOOL_BIN="${JAVA_HOME:-}/bin/keytool"
STUDIO_JAVA="/Applications/Android Studio.app/Contents/jbr/Contents/Home/bin"
[[ -x "$JAVA_BIN" ]] || JAVA_BIN="$STUDIO_JAVA/java"
[[ -x "$KEYTOOL_BIN" ]] || KEYTOOL_BIN="$STUDIO_JAVA/keytool"
[[ -x "$JAVA_BIN" ]] || JAVA_BIN="$(command -v java)"
[[ -x "$KEYTOOL_BIN" ]] || KEYTOOL_BIN="$(command -v keytool)"

TMP_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/sc-android-signing.XXXXXX")"
trap 'rm -rf "$TMP_ROOT"' EXIT

expect_rejected() {
  local label="$1" properties="$2" expected="$3"
  local output="$TMP_ROOT/$label.out"
  if "$JAVA_BIN" "$VALIDATOR" "$properties" "$TMP_ROOT" >"$output" 2>&1; then
    echo "FAIL: $label unexpectedly accepted" >&2
    exit 1
  fi
  if ! grep -Fq "$expected" "$output"; then
    echo "FAIL: $label rejected for the wrong reason" >&2
    sed -n '1,20p' "$output" >&2
    exit 1
  fi
  echo "PASS: $label rejected"
}

expect_accepted() {
  local label="$1" properties="$2"
  local output="$TMP_ROOT/$label.out"
  if ! "$JAVA_BIN" "$VALIDATOR" "$properties" "$TMP_ROOT" >"$output" 2>&1; then
    echo "FAIL: $label unexpectedly rejected" >&2
    sed -n '1,20p' "$output" >&2
    exit 1
  fi
  echo "PASS: $label accepted"
}

expect_rejected missing "$TMP_ROOT/missing.properties" "keystore.properties is missing"

PARTIAL_PROPERTIES="$TMP_ROOT/partial.properties"
printf '%s\n' 'storeFile=partial-release.jks' >"$PARTIAL_PROPERTIES"
expect_rejected partial "$PARTIAL_PROPERTIES" "missing signing properties"

DEBUG_STORE="$TMP_ROOT/debug.keystore"
DEBUG_PROPERTIES="$TMP_ROOT/debug.properties"
: >"$DEBUG_STORE"
printf '%s\n' \
  'storeFile=debug.keystore' \
  'storePassword=fixture-store-pass' \
  'keyAlias=androiddebugkey' \
  'keyPassword=fixture-key-pass' >"$DEBUG_PROPERTIES"
expect_rejected debug-identity "$DEBUG_PROPERTIES" "debug signing identities are forbidden"

# A standard Android Debug certificate must remain forbidden after both its file and alias are renamed.
RENAMED_DEBUG_STORE="$TMP_ROOT/renamed-release.jks"
RENAMED_DEBUG_PROPERTIES="$TMP_ROOT/renamed-debug.properties"
"$KEYTOOL_BIN" -genkeypair -noprompt -storetype JKS \
  -keystore "$RENAMED_DEBUG_STORE" -alias renamed-release \
  -storepass fixture-store-pass -keypass fixture-key-pass \
  -keyalg RSA -keysize 2048 -validity 2 \
  -dname 'CN=Android Debug, O=Android, C=US' \
  >"$TMP_ROOT/renamed-debug-keytool.out" 2>&1
printf '%s\n' \
  'storeFile=renamed-release.jks' \
  'storePassword=fixture-store-pass' \
  'keyAlias=renamed-release' \
  'keyPassword=fixture-key-pass' >"$RENAMED_DEBUG_PROPERTIES"
expect_rejected renamed-debug-certificate "$RENAMED_DEBUG_PROPERTIES" \
  "standard Android debug certificates are forbidden"

# Disposable, non-production fixture. It exists only under TMP_ROOT and is removed by the EXIT trap.
RELEASE_STORE="$TMP_ROOT/fixture-release.jks"
RELEASE_PROPERTIES="$TMP_ROOT/release.properties"
"$KEYTOOL_BIN" -genkeypair -noprompt -storetype JKS \
  -keystore "$RELEASE_STORE" -alias fixture-release \
  -storepass fixture-store-pass -keypass fixture-key-pass \
  -keyalg RSA -keysize 2048 -validity 2 \
  -dname 'CN=Disposable Android Signing Fixture, O=Superconnect Tests, C=CN' \
  >"$TMP_ROOT/keytool.out" 2>&1
printf '%s\n' \
  'storeFile=fixture-release.jks' \
  'storePassword=fixture-store-pass' \
  'keyAlias=fixture-release' \
  'keyPassword=fixture-key-pass' >"$RELEASE_PROPERTIES"
expect_accepted complete-release "$RELEASE_PROPERTIES"

if grep -Fq 'signingConfigs.getByName("debug")' "$BUILD_FILE"; then
  echo "FAIL: Gradle release still falls back to the debug signing config" >&2
  exit 1
fi
grep -Fq 'ReleaseSigningValidator.java' "$BUILD_FILE" || {
  echo "FAIL: Gradle does not invoke the release signing validator" >&2
  exit 1
}
grep -Fq 'dependsOn(validateReleaseSigning)' "$BUILD_FILE" || {
  echo "FAIL: release pre-build tasks do not depend on the signing validator" >&2
  exit 1
}
grep -Fq 'signingConfig = signingConfigs.getByName("release")' "$BUILD_FILE" || {
  echo "FAIL: release variants can fall through to an unsigned artifact" >&2
  exit 1
}
grep -Fq 'android_manual_release_retired' "$MANUAL_BUILDER" || {
  echo "FAIL: manual builder does not reject the retired release route" >&2; exit 1
}
if grep -Eq 'SC_ANDROID_RELEASE_|file:\$STORE_PASSWORD_FILE|harmony_release_publish\.py' \
    "$MANUAL_BUILDER"; then
  echo "FAIL: manual debug builder still contains a second release authority" >&2
  exit 1
fi
manual_log="$TMP_ROOT/manual-release.out"
manual_status=0
zsh "$MANUAL_BUILDER" --release >"$manual_log" 2>&1 || manual_status=$?
[[ "$manual_status" == 64 ]] && grep -Fq 'android_manual_release_retired' "$manual_log" || {
  echo "FAIL: manual --release did not fail closed before building" >&2; exit 1
}

echo "PASS: Gradle is the sole fail-closed Android release integration"
