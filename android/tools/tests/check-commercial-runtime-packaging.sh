#!/usr/bin/env bash
set -euo pipefail

ANDROID_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
ROOT="$(cd "$ANDROID_ROOT/.." && pwd)"
GRADLEW="$ANDROID_ROOT/gradlew"
SDK_ROOT="${SC_COMMERCIAL_RUNTIME_SDK_ROOT:-$ROOT/.build/commercial-runtime-sdk/aarch64-linux-android}"
JAVA_HOME="${JAVA_HOME:-/opt/homebrew/opt/openjdk@17/libexec/openjdk.jdk/Contents/Home}"
export JAVA_HOME
export ANDROID_HOME="${ANDROID_HOME:-${HOME:?}/Library/Android/sdk}"
export ANDROID_SDK_ROOT="$ANDROID_HOME"

[[ -x "$GRADLEW" && -x "$JAVA_HOME/bin/java" ]] || {
    echo 'android_runtime_packaging_missing_gradle_toolchain' >&2
    exit 73
}
grep -Fq 'SC_COMMERCIAL_RUNTIME_CONFIG_PATH' "$ANDROID_ROOT/build-apk.sh"
grep -Fq 'scCommercialRuntimeConfig' "$ANDROID_ROOT/build-apk.sh"
grep -Fq 'purchaseChannel == "approved-direct-apk"' "$ANDROID_ROOT/core-wire/build.gradle.kts"
grep -Fq 'arguments += "-DSC_COMMERCIAL_RUNTIME_SDK_ROOT="' \
    "$ANDROID_ROOT/core-wire/build.gradle.kts"
if grep -Fq '.build/commercial-runtime-sdk/aarch64-linux-android' \
    "$ANDROID_ROOT/core-wire/CMakeLists.txt"; then
    echo 'android_store_graph_may_ambiently_link_direct_runtime' >&2
    exit 1
fi
[[ -f "$SDK_ROOT/include/commercial_sdk.h" && -f "$SDK_ROOT/lib/libcommercial_sdk_ffi.a" &&
   -f "$SDK_ROOT/build.json" ]] || {
    echo 'android_runtime_packaging_missing_pinned_sdk_archive' >&2
    exit 73
}

TMP="$(mktemp -d "${TMPDIR:-/tmp}/sc-android-runtime-packaging.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT
CONFIG="$TMP/commercial-runtime-config.json"
OLD_CONFIG="$TMP/commercial-runtime-config-old-sdk.json"
MISSING_TRUST_CONFIG="$TMP/commercial-runtime-config-missing-trust.json"
WRONG_KEY_CONFIG="$TMP/commercial-runtime-config-wrong-key.json"
WRONG_AUDIENCE_CONFIG="$TMP/commercial-runtime-config-wrong-audience.json"
WRONG_ENVIRONMENT_CONFIG="$TMP/commercial-runtime-config-wrong-environment.json"
WRONG_WINDOW_CONFIG="$TMP/commercial-runtime-config-wrong-window.json"
FRACTIONAL_WINDOW_CONFIG="$TMP/commercial-runtime-config-fractional-window.json"
python3 - "$ROOT/commercial/sdk/config-successor-v2.json" "$CONFIG" <<'PY'
import json
import pathlib
import sys
source = json.loads(pathlib.Path(sys.argv[1]).read_text())
android = next(entry for entry in source["directLicenseV2"] if entry["platform"] == "android")
config = android["operatorConfigs"]["sandbox"]
pathlib.Path(sys.argv[2]).write_text(json.dumps(config, separators=(",", ":")))
PY
sed 's/"version":"1.3.0"/"version":"1.1.0"/' "$CONFIG" >"$OLD_CONFIG"
python3 - "$CONFIG" "$MISSING_TRUST_CONFIG" "$WRONG_KEY_CONFIG" \
  "$WRONG_AUDIENCE_CONFIG" "$WRONG_ENVIRONMENT_CONFIG" "$WRONG_WINDOW_CONFIG" \
  "$FRACTIONAL_WINDOW_CONFIG" <<'PY'
import copy
import json
import pathlib
import sys
config = json.loads(pathlib.Path(sys.argv[1]).read_text())
variants = []
missing = copy.deepcopy(config)
del missing["licenseV2Trust"]
variants.append(missing)
wrong_key = copy.deepcopy(config)
wrong_key["licenseV2Trust"]["verificationKeys"][0]["publicKeySec1Base64Url"] = (
    "BMDUeXxJRgRWAnLKAh348RX-HjozXhc4mALIspf0IkbUMdhGdaK__N4FoxJTekGivL2Ga1ssC4mSZf9FnnwN_WI"
)
variants.append(wrong_key)
wrong_audience = copy.deepcopy(config)
wrong_audience["licenseV2Trust"]["audience"] = "com.superconnect.mac"
variants.append(wrong_audience)
wrong_environment = copy.deepcopy(config)
wrong_environment["environment"] = "production"
variants.append(wrong_environment)
wrong_window = copy.deepcopy(config)
wrong_window["licenseV2Trust"]["verificationKeys"][0]["verifyFrom"] = 2
variants.append(wrong_window)
fractional_window = copy.deepcopy(config)
fractional_window["licenseV2Trust"]["verificationKeys"][0]["verifyFrom"] = 1.5
variants.append(fractional_window)
for path, value in zip(sys.argv[2:], variants):
    pathlib.Path(path).write_text(json.dumps(value, separators=(",", ":")))
PY

run_gradle() {
    "$GRADLEW" --no-daemon --console=plain -p "$ANDROID_ROOT" "$@"
}

expect_failure() {
    local marker="$1"
    shift
    local log="$TMP/failure.log"
    if run_gradle "$@" >"$log" 2>&1; then
        echo "runtime packaging expected failure missing: $marker" >&2
        exit 1
    fi
    grep -Fq "$marker" "$log" || {
        echo "runtime packaging failure diagnostic missing: $marker" >&2
        sed -n '1,120p' "$log" >&2
        exit 1
    }
}

GENERATED="$ANDROID_ROOT/app/build/generated/sc-commercial-runtime-assets/commercial-runtime-config.json"
run_gradle :app:prepareCommercialRuntimeConfigAssets \
    -PscPurchaseChannel=approved-direct-apk \
    -PscCommercialRuntimeConfig="$CONFIG" \
    -PscCommercialRuntimeSdkRoot="$SDK_ROOT"
cmp -s "$CONFIG" "$GENERATED"

run_gradle :app:mergeStandardDebugAssets \
    -PscPurchaseChannel=approved-direct-apk \
    -PscCommercialRuntimeConfig="$CONFIG" \
    -PscCommercialRuntimeSdkRoot="$SDK_ROOT"
merged_runtime_config() {
    find "$ANDROID_ROOT/app/build/intermediates" -path '*assets*' \
        -name commercial-runtime-config.json -type f -print -quit 2>/dev/null
}
MERGED="$(merged_runtime_config)"
[[ -n "$MERGED" ]] && cmp -s "$CONFIG" "$MERGED"

run_gradle :app:mergeStandardDebugAssets \
    -PscPurchaseChannel=appgallery-store \
    -PscCommercialRuntimeSdkRoot="$SDK_ROOT"
[[ ! -e "$GENERATED" ]]
[[ -z "$(merged_runtime_config)" ]]

run_gradle :app:mergeStandardDebugAssets \
    -PscPurchaseChannel=approved-direct-apk \
    -PscCommercialRuntimeSdkRoot="$SDK_ROOT"
[[ ! -e "$GENERATED" ]]
[[ -z "$(merged_runtime_config)" ]]

expect_failure scCommercialRuntimeConfig_file_missing \
    :app:prepareCommercialRuntimeConfigAssets \
    -PscPurchaseChannel=approved-direct-apk \
    -PscCommercialRuntimeConfig="$TMP/missing.json" \
    -PscCommercialRuntimeSdkRoot="$SDK_ROOT"
expect_failure scCommercialRuntimeConfig_requires_approved_direct_apk \
    :app:prepareCommercialRuntimeConfigAssets \
    -PscPurchaseChannel=appgallery-store \
    -PscCommercialRuntimeConfig="$CONFIG" \
    -PscCommercialRuntimeSdkRoot="$SDK_ROOT"
expect_failure scCommercialRuntimeConfig_requires_scCommercialRuntimeSdkRoot \
    :app:prepareCommercialRuntimeConfigAssets \
    -PscPurchaseChannel=approved-direct-apk \
    -PscCommercialRuntimeConfig="$CONFIG"
expect_failure scCommercialRuntimeConfig_requires_sdk_1_3_0_v2 \
    :app:prepareCommercialRuntimeConfigAssets \
    -PscPurchaseChannel=approved-direct-apk \
    -PscCommercialRuntimeConfig="$OLD_CONFIG" \
    -PscCommercialRuntimeSdkRoot="$SDK_ROOT"
expect_failure scCommercialRuntimeConfig_requires_sdk_1_3_0_v2 \
    :app:prepareCommercialRuntimeConfigAssets \
    -PscPurchaseChannel=approved-direct-apk \
    -PscCommercialRuntimeConfig="$MISSING_TRUST_CONFIG" \
    -PscCommercialRuntimeSdkRoot="$SDK_ROOT"
expect_failure scCommercialRuntimeConfig_requires_sdk_1_3_0_v2 \
    :app:prepareCommercialRuntimeConfigAssets \
    -PscPurchaseChannel=approved-direct-apk \
    -PscCommercialRuntimeConfig="$WRONG_KEY_CONFIG" \
    -PscCommercialRuntimeSdkRoot="$SDK_ROOT"
expect_failure scCommercialRuntimeConfig_requires_sdk_1_3_0_v2 \
    :app:prepareCommercialRuntimeConfigAssets \
    -PscPurchaseChannel=approved-direct-apk \
    -PscCommercialRuntimeConfig="$WRONG_AUDIENCE_CONFIG" \
    -PscCommercialRuntimeSdkRoot="$SDK_ROOT"
expect_failure scCommercialRuntimeConfig_requires_sdk_1_3_0_v2 \
    :app:prepareCommercialRuntimeConfigAssets \
    -PscPurchaseChannel=approved-direct-apk \
    -PscCommercialRuntimeConfig="$WRONG_ENVIRONMENT_CONFIG" \
    -PscCommercialRuntimeSdkRoot="$SDK_ROOT"

expect_failure scCommercialRuntimeConfig_requires_sdk_1_3_0_v2 \
    :app:prepareCommercialRuntimeConfigAssets \
    -PscPurchaseChannel=approved-direct-apk \
    -PscCommercialRuntimeConfig="$WRONG_WINDOW_CONFIG" \
    -PscCommercialRuntimeSdkRoot="$SDK_ROOT"

expect_failure scCommercialRuntimeConfig_requires_sdk_1_3_0_v2 \
    :app:prepareCommercialRuntimeConfigAssets \
    -PscPurchaseChannel=approved-direct-apk \
    -PscCommercialRuntimeConfig="$FRACTIONAL_WINDOW_CONFIG" \
    -PscCommercialRuntimeSdkRoot="$SDK_ROOT"

run_gradle :app:prepareCommercialRuntimeConfigAssets \
    -PscPurchaseChannel=approved-direct-apk \
    -PscCommercialRuntimeSdkRoot="$SDK_ROOT"
[[ ! -e "$GENERATED" ]]

# Release adds a mandatory-input gate; debug and Store composition above remain unchanged.
run_gradle :app:assembleStandardRelease --dry-run \
    -PscPurchaseChannel=approved-direct-apk >"$TMP/release-graph.log"
grep -Fq ':app:validateDirectReleaseRuntimeInputs' "$TMP/release-graph.log"
expect_failure android_direct_release_requires_runtime_config \
    :app:validateDirectReleaseRuntimeInputs \
    -PscPurchaseChannel=approved-direct-apk \
    -PscCommercialRuntimeSdkRoot="$SDK_ROOT"
run_gradle :app:validateDirectReleaseRuntimeInputs \
    -PscPurchaseChannel=approved-direct-apk \
    -PscCommercialRuntimeConfig="$CONFIG" \
    -PscCommercialRuntimeSdkRoot="$SDK_ROOT"
[[ -e "$GENERATED" ]] && cmp -s "$CONFIG" "$GENERATED"
run_gradle :app:validateDirectReleaseRuntimeInputs \
    -PscPurchaseChannel=appgallery-store
[[ ! -e "$GENERATED" ]]

echo 'android commercial runtime 1.3 packaging checks ok'
