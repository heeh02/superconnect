#!/usr/bin/env bash
set -euo pipefail

ANDROID_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
KOTLINC="${KOTLINC:-$(command -v kotlinc || true)}"
JAVA="${JAVA:-$(command -v java || true)}"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/sc-android-root-access.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT

[[ -x "$KOTLINC" && -x "$JAVA" ]] || {
  echo 'android_internal_root_access_missing_host_toolchain' >&2
  exit 73
}

"$KOTLINC" \
  "$ANDROID_ROOT/app/src/main/kotlin/com/superconnect/receiver/InternalRootAccessPolicy.kt" \
  "$ANDROID_ROOT/app/src/testFixtures/kotlin/com/superconnect/receiver/InternalRootAccessPolicyCheck.kt" \
  -include-runtime -d "$TMP/internal-root-access.jar"
"$JAVA" -jar "$TMP/internal-root-access.jar"

echo 'android internal root access checks ok'
