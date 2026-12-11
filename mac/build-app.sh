#!/bin/zsh
# Build the sole Mac Standard companion composition.
#
# By default this signs with a stable self-signed certificate for product-isolated local builds.
# A shared-Keychain build must instead provide an Apple signing identity and explicit entitlements;
# the final-artifact gate below refuses to infer sharing from a certificate or Team ID alone.
set -euo pipefail
cd "$(dirname "$0")"
source app/product-identities.conf
REPOSITORY_ROOT="$(cd .. && pwd)"
TOOLCHAIN_LOCK="$REPOSITORY_ROOT/release/TOOLCHAINS.lock.json"
[[ -f "$TOOLCHAIN_LOCK" && ! -L "$TOOLCHAIN_LOCK" ]] || {
  print -u2 -- 'mac_toolchain_lock_missing_or_unsafe'; exit 1
}

print_usage() {
  print -- "usage: $0 [--edition standard] [--dist]"
  print -- "       SC_MAC_GUI_COMPOSITION=standard $0 [--dist]"
  print -- "       SC_MAC_COMMERCIAL_RUNTIME_CONFIG_PATH=/abs/config.json $0"
  print -- "       SC_MAC_COMMERCIAL_RUNTIME_SDK_PACKAGE_SET_ROOT=/abs/sdk/e682654 SC_MAC_COMMERCIAL_RUNTIME_SDK_SYMBOL_TOOL=/abs/llvm-nm $0"
  print -- "       SC_CODESIGN_ENTITLEMENTS=/abs/app.entitlements SC_MAC_PROVISIONING_PROFILE_PATH=/abs/profile $0"
}

DIST=0
CLI_EDITION=""
while (( $# > 0 )); do
  case "$1" in
    --dist)
      (( DIST == 0 )) || { print -u2 -- "error: --dist was provided more than once"; exit 64; }
      DIST=1
      shift
      ;;
    --edition)
      (( $# >= 2 )) || { print -u2 -- "error: --edition requires standard"; exit 64; }
      [[ -z "$CLI_EDITION" ]] || { print -u2 -- "error: --edition was provided more than once"; exit 64; }
      CLI_EDITION="$2"
      shift 2
      ;;
    -h|--help)
      print_usage
      exit 0
      ;;
    *)
      print -u2 -- "error: unknown argument: $1"
      print_usage >&2
      exit 64
      ;;
  esac
done

if (( DIST == 1 )) && [[ -z "${SC_MAC_COMMERCIAL_RUNTIME_CONFIG_PATH:-}" ]]; then
  print -u2 -- 'mac_formal_runtime_config_required'; exit 1;
fi

if [[ -n "$CLI_EDITION" && -n "${SC_MAC_GUI_COMPOSITION:-}" &&
      "$CLI_EDITION" != "${SC_MAC_GUI_COMPOSITION:-}" ]]; then
  print -u2 -- "error: --edition conflicts with SC_MAC_GUI_COMPOSITION"
  exit 64
fi
GUI_COMPOSITION="${CLI_EDITION:-${SC_MAC_GUI_COMPOSITION:-standard}}"
PRODUCT_EDITION="${SC_PRODUCT_EDITION:-$GUI_COMPOSITION}"
case "$GUI_COMPOSITION" in
  standard)
    GUI_PRODUCT="superconnect-app-standard"
    EXPECTED_EDITION=standard
    EXPECTED_APP_NAME="$SC_MAC_STANDARD_APP_NAME"
    EXPECTED_DISPLAY_NAME="$SC_MAC_STANDARD_DISPLAY_NAME"
    EXPECTED_EXECUTABLE_NAME="$SC_MAC_STANDARD_EXECUTABLE_NAME"
    EXPECTED_BUNDLE_ID="$SC_MAC_STANDARD_BUNDLE_ID"
    RELEASE_ROLES_JSON='["sender"]'
    RELEASE_CAPABILITIES_JSON='["authenticated-records","input-return","projection-extend","projection-mirror","projection-primary","tcp-source","udp-video"]'
    RELEASE_PRIVATE_MARKERS_JSON='[]'
    ;;
  *) echo "error: SC_MAC_GUI_COMPOSITION must be standard" >&2; exit 64 ;;
esac
if (( DIST == 1 )); then
  [[ "$GUI_COMPOSITION" == standard ]] || exit 65
fi

APP_NAME="${SC_APP_NAME:-$EXPECTED_APP_NAME}"
DISPLAY_NAME="${SC_DISPLAY_NAME:-$EXPECTED_DISPLAY_NAME}"
EXECUTABLE_NAME="${SC_EXECUTABLE_NAME:-$EXPECTED_EXECUTABLE_NAME}"
BUNDLE_ID="${SC_BUNDLE_ID:-$EXPECTED_BUNDLE_ID}"
SHORT_VERSION="${SC_SHORT_VERSION:-$SC_MAC_RELEASE_SHORT_VERSION}"
BUILD_VERSION="${SC_BUILD_VERSION:-$SC_MAC_RELEASE_BUILD_VERSION}"
APP="${SC_APP_PATH:-$HOME/Desktop/$APP_NAME.app}"
DEBUG_INFO_FORMAT="${SC_MAC_DEBUG_INFO_FORMAT:-}"
DEBUG_INFO_ARGS=()
case "$DEBUG_INFO_FORMAT" in
  "") ;;
  dwarf|none) DEBUG_INFO_ARGS=(-debug-info-format "$DEBUG_INFO_FORMAT") ;;
  *) echo "error: SC_MAC_DEBUG_INFO_FORMAT must be dwarf, none, or empty" >&2; exit 64 ;;
esac

if [[ "$PRODUCT_EDITION" != "$EXPECTED_EDITION" ||
      "$APP_NAME" != "$EXPECTED_APP_NAME" ||
      "$DISPLAY_NAME" != "$EXPECTED_DISPLAY_NAME" ||
      "$EXECUTABLE_NAME" != "$EXPECTED_EXECUTABLE_NAME" ||
      "$BUNDLE_ID" != "$EXPECTED_BUNDLE_ID" ||
      "$SHORT_VERSION" != "$SC_MAC_RELEASE_SHORT_VERSION" ||
      "$BUILD_VERSION" != "$SC_MAC_RELEASE_BUILD_VERSION" ]]; then
  echo "error: $GUI_COMPOSITION build identity differs from app/product-identities.conf" >&2
  exit 65
fi
if [[ "${APP:t}" != "$EXPECTED_APP_NAME.app" ]]; then
  echo "error: $GUI_COMPOSITION app path must end in $EXPECTED_APP_NAME.app: $APP" >&2
  exit 65
fi

# The selected SDK 1.3 successor is currently source-adoption input only. Formal distribution must
# stop before inspecting signing identities, creating a keychain, compiling or assembling until a
# separately reviewed authority replaces both explicit states below. The 1..4102444800 inspection
# window is deliberately not treated as an approved deployment rotation schedule.
if (( DIST == 1 )); then
  /usr/bin/python3 - "$REPOSITORY_ROOT/commercial/sdk/config-successor-v2.json" <<'PY'
import json
import sys
from pathlib import Path

try:
    successor = json.loads(Path(sys.argv[1]).read_text(encoding="utf-8"))
    status = successor["status"]
    window_status = successor["verificationKeyWindow"]["status"]
except (OSError, UnicodeError, json.JSONDecodeError, KeyError, TypeError):
    raise SystemExit("mac_formal_runtime_release_authority_invalid")
if status != "RELEASE_CONFIGURATION_APPROVED":
    raise SystemExit("mac_formal_runtime_successor_not_release_approved")
if window_status != "DEPLOYMENT_ROTATION_APPROVED":
    raise SystemExit("mac_formal_runtime_key_window_not_release_approved")
PY
fi

KEYCHAIN_MODE="${SC_KEYCHAIN_SHARING_MODE:-product-isolated}"
SHARED_KEYCHAIN_GROUP="${SC_SHARED_KEYCHAIN_ACCESS_GROUP:-}"
SIGN_ENTITLEMENTS="${SC_CODESIGN_ENTITLEMENTS:-}"
PROVISIONING_PROFILE="${SC_MAC_PROVISIONING_PROFILE_PATH:-}"
if (( DIST == 1 )) && [[ "$KEYCHAIN_MODE" != product-isolated ]]; then
  print -u2 -- "error: --dist requires SC_KEYCHAIN_SHARING_MODE=product-isolated"
  exit 65
fi
case "$KEYCHAIN_MODE" in
  product-isolated)
    [[ -z "$SHARED_KEYCHAIN_GROUP" ]] || {
      echo "error: product-isolated build cannot declare a shared Keychain group" >&2
      exit 65
    }
    ;;
  shared)
    [[ -n "$SHARED_KEYCHAIN_GROUP" && -n "$SIGN_ENTITLEMENTS" && -f "$SIGN_ENTITLEMENTS" ]] || {
      echo "error: shared mode requires SC_SHARED_KEYCHAIN_ACCESS_GROUP and SC_CODESIGN_ENTITLEMENTS" >&2
      exit 65
    }
    [[ -n "${SC_CODESIGN_IDENTITY:-}" && "${SC_CODESIGN_IDENTITY:-}" != "-" ]] || {
      echo "error: shared mode requires an explicit non-ad-hoc Apple signing identity" >&2
      exit 65
    }
    ;;
  *) echo "error: SC_KEYCHAIN_SHARING_MODE must be product-isolated or shared" >&2; exit 65 ;;
esac

KC="$HOME/Library/Keychains/superconnect-signing.keychain-db"
KCPASS="superconnect-dev"
CN="Superconnect Self-Signed"
SIGN_IDENTITY="${SC_CODESIGN_IDENTITY:-}"
if [[ -z "$SIGN_IDENTITY" ]]; then
  # TCC binds Screen Recording to the app's code requirement. Prefer the one unambiguous valid
  # Apple Development identity when this machine has one; a locally generated certificate may be
  # stable byte-for-byte yet still fail Apple's platform requirement on current macOS releases.
  APPLE_DEVELOPMENT_IDENTITIES=("${(@f)$(
    security find-identity -v -p codesigning 2>/dev/null | \
      awk -F\" '$2 ~ /^Apple Development:/ { print $2 }'
  )}")
  case ${#APPLE_DEVELOPMENT_IDENTITIES[@]} in
    0) SIGN_IDENTITY="$CN" ;;
    1)
      SIGN_IDENTITY="$APPLE_DEVELOPMENT_IDENTITIES[1]"
      echo "▸ using stable Apple Development identity for local TCC authorization"
      ;;
    *)
      print -u2 -- "error: multiple Apple Development identities; set SC_CODESIGN_IDENTITY explicitly"
      exit 65
      ;;
  esac
fi
SIGN_KEYCHAIN="${SC_CODESIGN_KEYCHAIN:-}"
case "$SIGN_IDENTITY" in
  -) SIGNING_MODE=ad-hoc ;;
  "$CN") SIGNING_MODE=local-self-signed ;;
  *) SIGNING_MODE=apple-team ;;
esac
if (( DIST == 1 )); then
  [[ "$SIGN_IDENTITY" == 'Developer ID Application: '* &&
      "$SIGN_IDENTITY" != *$'\n'* ]] || {
    print -u2 -- 'mac_formal_developer_id_required'; exit 1
  }
  [[ "${SC_MAC_EXPECTED_SIGNER_SHA256:-}" =~ '^[0-9a-f]{64}$' ]] || {
    print -u2 -- 'mac_formal_expected_signer_sha256_required'; exit 1
  }
  [[ -z "$(/usr/bin/git -C "$REPOSITORY_ROOT" status --porcelain=v1 --untracked-files=all)" ]] || {
    print -u2 -- 'mac_formal_source_must_be_clean'; exit 1
  }
  [[ ! -e "$APP" && ! -L "$APP" ]] || {
    print -u2 -- 'mac_formal_app_output_must_be_new'; exit 1
  }
  [[ -d "${APP:h}" && ! -L "${APP:h}" ]] || {
    print -u2 -- 'mac_formal_app_parent_must_be_existing_directory'; exit 1
  }
  if [[ -n "$SIGN_KEYCHAIN" ]]; then
    [[ -f "$SIGN_KEYCHAIN" && ! -L "$SIGN_KEYCHAIN" ]] || {
      print -u2 -- 'mac_formal_signing_keychain_must_be_regular'; exit 1
    }
    FORMAL_IDENTITIES="$(/usr/bin/security find-identity -v -p codesigning "$SIGN_KEYCHAIN")"
  else
    FORMAL_IDENTITIES="$(/usr/bin/security find-identity -v -p codesigning)"
  fi
  [[ "$FORMAL_IDENTITIES" == *\"$SIGN_IDENTITY\"* ]] || {
    print -u2 -- 'mac_formal_developer_id_identity_unavailable'; exit 1
  }
fi

COMMERCIAL_LICENSE_CONFIG="${SC_MAC_COMMERCIAL_LICENSE_CONFIG_PATH:-app/commercial-license-config.json}"
COMMERCIAL_RUNTIME_CONFIG="${SC_MAC_COMMERCIAL_RUNTIME_CONFIG_PATH:-}"
if [[ -n "$COMMERCIAL_RUNTIME_CONFIG" ]]; then
  [[ -f "$COMMERCIAL_RUNTIME_CONFIG" && ! -L "$COMMERCIAL_RUNTIME_CONFIG" ]] || {
    print -u2 -- 'mac_runtime_config_input_must_be_regular'; exit 1;
  }
  /usr/bin/python3 - "$COMMERCIAL_RUNTIME_CONFIG" \
    "$REPOSITORY_ROOT/commercial/sdk/config-successor-v2.json" <<'PY'
import json
import sys
from pathlib import Path

try:
    supplied = json.loads(Path(sys.argv[1]).read_text(encoding="utf-8"))
    successor = json.loads(Path(sys.argv[2]).read_text(encoding="utf-8"))
    expected = next(
        item["operatorConfigs"]["production"] for item in successor["directLicenseV2"]
        if item["platform"] == "macos" and item["packageId"] == "apple-universal"
    )
except (OSError, UnicodeError, json.JSONDecodeError, KeyError, StopIteration, TypeError):
    raise SystemExit("mac_runtime_config_successor_unavailable")
if supplied != expected:
    raise SystemExit("mac_runtime_config_not_selected_successor")
PY
fi
if (( DIST == 1 )); then
  [[ -n "$COMMERCIAL_RUNTIME_CONFIG" ]] || {
    print -u2 -- 'mac_formal_runtime_config_required'; exit 1;
  }
  [[ -n "${SC_MAC_COMMERCIAL_LICENSE_CONFIG_PATH:-}" ]] || {
    print -u2 -- 'mac_formal_production_commercial_config_required'; exit 1;
  }
  [[ -f "$COMMERCIAL_LICENSE_CONFIG" && ! -L "$COMMERCIAL_LICENSE_CONFIG" ]] || {
    print -u2 -- 'mac_formal_production_commercial_config_must_be_regular'; exit 1;
  }
  /usr/bin/python3 - "$COMMERCIAL_LICENSE_CONFIG" \
    "$REPOSITORY_ROOT/commercial/sdk/config-successor-v2.json" <<'PY'
import json
import sys
from pathlib import Path

try:
    document = json.loads(Path(sys.argv[1]).read_text(encoding="utf-8"))
    successor = json.loads(Path(sys.argv[2]).read_text(encoding="utf-8"))
    runtime = next(
        item["operatorConfigs"]["production"] for item in successor["directLicenseV2"]
        if item["platform"] == "macos" and item["packageId"] == "apple-universal"
    )
    trust = runtime["licenseV2Trust"]
    expected_key = {
        "kid": trust["verificationKeys"][0]["keyId"],
        "publicKeySEC1Base64URL": trust["verificationKeys"][0]["publicKeySec1Base64Url"],
    }
except (OSError, UnicodeError, json.JSONDecodeError, KeyError, StopIteration, TypeError, IndexError):
    raise SystemExit("mac_formal_production_commercial_config_invalid")

if not isinstance(document, dict) or document.get("contract") != \
        "superconnect.mac-commercial-license-config.v1":
    raise SystemExit("mac_formal_production_commercial_config_invalid")
if document.get("environment") != "PRODUCTION":
    raise SystemExit("mac_formal_production_commercial_config_not_production")
if document.get("issuer") != trust["issuer"] or \
        document.get("audience") != trust["audience"] or \
        document.get("refreshUrl") != \
            "https://commercial.geminihe.org/v1/tenants/superconnect/grants/refresh" or \
        document.get("verificationKeys") != [expected_key] or \
        "checkoutUrl" in document:
    raise SystemExit("mac_formal_production_commercial_trust_mismatch")
PY
fi

CORE_FFI_LIBRARY_PATH="${SC_MAC_CORE_FFI_LIBRARY_PATH:-$REPOSITORY_ROOT/.build/core-ffi/apple-universal/ffi-release}"
COMMERCIAL_FFI_LIBRARY_PATH="${SC_MAC_COMMERCIAL_FFI_LIBRARY_PATH:-$REPOSITORY_ROOT/.build/commercial-ffi/apple-universal/ffi-release}"
[[ -f "$CORE_FFI_LIBRARY_PATH/libsuperconnect_core.a" &&
   ! -L "$CORE_FFI_LIBRARY_PATH/libsuperconnect_core.a" ]] || {
  print -u2 -- "mac_core_ffi_archive_missing: $CORE_FFI_LIBRARY_PATH/libsuperconnect_core.a"
  exit 1
}
[[ -f "$COMMERCIAL_FFI_LIBRARY_PATH/libsuperconnect_commercial.a" &&
   ! -L "$COMMERCIAL_FFI_LIBRARY_PATH/libsuperconnect_commercial.a" ]] || {
  print -u2 -- "mac_commercial_ffi_archive_missing: $COMMERCIAL_FFI_LIBRARY_PATH/libsuperconnect_commercial.a"
  exit 1
}
[[ -z "${SC_MAC_COMMERCIAL_RUNTIME_SDK_SOURCE:-}" ]] || {
  print -u2 -- 'mac_runtime_sdk_source_build_forbidden: provide prebuilt library/include paths'
  exit 1
}
export SC_MAC_CORE_FFI_LIBRARY_PATH="$CORE_FFI_LIBRARY_PATH"
export SC_MAC_COMMERCIAL_FFI_LIBRARY_PATH="$COMMERCIAL_FFI_LIBRARY_PATH"

if [[ "$SIGN_IDENTITY" == "$CN" ]]; then
  SIGN_KEYCHAIN="$KC"
  if ! security find-certificate -c "$CN" "$KC" >/dev/null 2>&1; then
    echo "▸ bootstrapping self-signed signing cert ($CN)…"
    SIGN_TMP="$(mktemp -d "${TMPDIR:-/tmp}/sc-signing.XXXXXX")"
    trap 'rm -rf "$SIGN_TMP"' EXIT
    openssl req -x509 -newkey rsa:2048 -nodes -keyout "$SIGN_TMP/key.pem" \
      -out "$SIGN_TMP/cert.pem" -days 3650 -subj "/CN=$CN" \
      -addext "basicConstraints=critical,CA:false" \
      -addext "keyUsage=critical,digitalSignature" \
      -addext "extendedKeyUsage=critical,codeSigning" >/dev/null 2>&1
    openssl pkcs12 -export -inkey "$SIGN_TMP/key.pem" -in "$SIGN_TMP/cert.pem" \
      -out "$SIGN_TMP/signing.p12" -passout "pass:$KCPASS" -name "$CN" >/dev/null 2>&1
    security create-keychain -p "$KCPASS" "$KC" 2>/dev/null || true
    security set-keychain-settings "$KC"
    security unlock-keychain -p "$KCPASS" "$KC"
    CURRENT_KEYCHAINS=("${(@f)$(security list-keychains -d user | \
      sed -E 's/^[[:space:]]*"//; s/"[[:space:]]*$//')}" "$KC")
    security list-keychains -d user -s "${CURRENT_KEYCHAINS[@]}"
    security import "$SIGN_TMP/signing.p12" -k "$KC" -P "$KCPASS" -T /usr/bin/codesign
    security set-key-partition-list -S apple-tool:,apple:,codesign: -s \
      -k "$KCPASS" "$KC" >/dev/null 2>&1
  fi
  security unlock-keychain -p "$KCPASS" "$KC" 2>/dev/null || true
fi

echo "▸ compiling (release, universal arm64 + x86_64)…"
MODULE_CACHE_ROOT="${SC_MAC_MODULE_CACHE_ROOT:-$REPOSITORY_ROOT/.build/apple-module-cache}"
export CLANG_MODULE_CACHE_PATH="${CLANG_MODULE_CACHE_PATH:-$MODULE_CACHE_ROOT/clang}"
export SWIFTPM_MODULECACHE_OVERRIDE="${SWIFTPM_MODULECACHE_OVERRIDE:-$MODULE_CACHE_ROOT/swiftpm}"
mkdir -p "$CLANG_MODULE_CACHE_PATH" "$SWIFTPM_MODULECACHE_OVERRIDE"
RUNTIME_SDK_LIBRARY_PATH=""
RUNTIME_SDK_INCLUDE_PATH=""
RUNTIME_SDK_PACKAGE_SET_ROOT="${SC_MAC_COMMERCIAL_RUNTIME_SDK_PACKAGE_SET_ROOT:-}"
RUNTIME_SDK_SYMBOL_TOOL="${SC_MAC_COMMERCIAL_RUNTIME_SDK_SYMBOL_TOOL:-}"
RUNTIME_SDK_INSPECTION_RECEIPT="${SC_MAC_COMMERCIAL_RUNTIME_SDK_INSPECTION_RECEIPT:-$REPOSITORY_ROOT/.build/commercial-runtime-sdk/apple-universal-inspection.json}"
RUNTIME_SDK_ROOT="${SC_MAC_COMMERCIAL_RUNTIME_SDK_OUTPUT:-$REPOSITORY_ROOT/.build/commercial-runtime-sdk/apple-universal}"
if [[ -n "$RUNTIME_SDK_PACKAGE_SET_ROOT" ]]; then
  [[ -d "$RUNTIME_SDK_PACKAGE_SET_ROOT" && ! -L "$RUNTIME_SDK_PACKAGE_SET_ROOT" ]] || {
    print -u2 -- 'mac_runtime_sdk_package_set_root_invalid'; exit 1;
  }
  [[ -x "$RUNTIME_SDK_SYMBOL_TOOL" && ! -L "$RUNTIME_SDK_SYMBOL_TOOL" ]] || {
    print -u2 -- 'mac_runtime_sdk_llvm_nm_required'; exit 1;
  }
  [[ -z "${SC_MAC_COMMERCIAL_RUNTIME_SDK_LIBRARY_PATH:-}" &&
     -z "${SC_MAC_COMMERCIAL_RUNTIME_SDK_INCLUDE_PATH:-}" &&
     -z "${SC_MAC_COMMERCIAL_RUNTIME_SDK_OUTPUT:-}" ]] || {
    print -u2 -- 'mac_runtime_sdk_package_set_conflicts_with_manual_paths'; exit 1;
  }
  mkdir -p "${RUNTIME_SDK_INSPECTION_RECEIPT:h}"
  "$REPOSITORY_ROOT/tools/check-commercial-runtime-sdk-package.sh" \
    "$RUNTIME_SDK_PACKAGE_SET_ROOT" --package-id apple-universal \
    --symbol-tool "$RUNTIME_SDK_SYMBOL_TOOL" \
    --receipt "$RUNTIME_SDK_INSPECTION_RECEIPT"
  RUNTIME_SDK_ROOT="$RUNTIME_SDK_PACKAGE_SET_ROOT/apple-universal"
  RUNTIME_SDK_LIBRARY_PATH="$RUNTIME_SDK_ROOT/lib"
  RUNTIME_SDK_INCLUDE_PATH="$RUNTIME_SDK_ROOT/include"
elif [[ -n "${SC_MAC_COMMERCIAL_RUNTIME_SDK_LIBRARY_PATH:-}" ||
        -n "${SC_MAC_COMMERCIAL_RUNTIME_SDK_INCLUDE_PATH:-}" ]]; then
  [[ -n "${SC_MAC_COMMERCIAL_RUNTIME_SDK_LIBRARY_PATH:-}" &&
     -n "${SC_MAC_COMMERCIAL_RUNTIME_SDK_INCLUDE_PATH:-}" ]] || {
    print -u2 -- 'mac_runtime_sdk_library_and_include_required'; exit 1;
  }
  RUNTIME_SDK_LIBRARY_PATH="$SC_MAC_COMMERCIAL_RUNTIME_SDK_LIBRARY_PATH"
  RUNTIME_SDK_INCLUDE_PATH="$SC_MAC_COMMERCIAL_RUNTIME_SDK_INCLUDE_PATH"
elif [[ -f "$RUNTIME_SDK_ROOT/lib/libcommercial_sdk_ffi.a" ]]; then
  RUNTIME_SDK_LIBRARY_PATH="$RUNTIME_SDK_ROOT/lib"
  RUNTIME_SDK_INCLUDE_PATH="$RUNTIME_SDK_ROOT/include"
fi

if [[ -n "$COMMERCIAL_RUNTIME_CONFIG" && -z "$RUNTIME_SDK_PACKAGE_SET_ROOT" ]]; then
  print -u2 -- 'mac_runtime_config_requires_inspected_sdk_package'; exit 1
fi

if [[ -n "$RUNTIME_SDK_LIBRARY_PATH" ]]; then
  [[ -n "$COMMERCIAL_RUNTIME_CONFIG" ]] || {
    print -u2 -- 'mac_runtime_sdk_requires_runtime_config'; exit 1;
  }
  RUNTIME_SDK_ARCHIVE="$RUNTIME_SDK_LIBRARY_PATH/libcommercial_sdk_ffi.a"
  [[ -f "$RUNTIME_SDK_ARCHIVE" && ! -L "$RUNTIME_SDK_ARCHIVE" ]] || {
    print -u2 -- 'mac_runtime_sdk_archive_missing'; exit 1;
  }
  [[ -f "$RUNTIME_SDK_INCLUDE_PATH/commercial_sdk.h" &&
     -f "$RUNTIME_SDK_LIBRARY_PATH/../build.json" ]] || {
    print -u2 -- 'mac_runtime_sdk_metadata_missing'; exit 1;
  }
  RUNTIME_SDK_ARCHS="$(lipo -archs "$RUNTIME_SDK_ARCHIVE" 2>/dev/null || true)"
  [[ "$RUNTIME_SDK_ARCHS" == *arm64* && "$RUNTIME_SDK_ARCHS" == *x86_64* ]] || {
    print -u2 -- 'mac_runtime_sdk_universal_required'; exit 1;
  }
  export SC_MAC_COMMERCIAL_RUNTIME_SDK_LIBRARY_PATH="$RUNTIME_SDK_LIBRARY_PATH"
  export SC_MAC_COMMERCIAL_RUNTIME_SDK_INCLUDE_PATH="$RUNTIME_SDK_INCLUDE_PATH"
  echo "▸ using universal commercial runtime SDK ($RUNTIME_SDK_ARCHS)"
else
  unset SC_MAC_COMMERCIAL_RUNTIME_SDK_LIBRARY_PATH
  unset SC_MAC_COMMERCIAL_RUNTIME_SDK_INCLUDE_PATH
  if [[ -n "$COMMERCIAL_RUNTIME_CONFIG" ]]; then
    print -u2 -- 'mac_runtime_config_requires_runtime_sdk'; exit 1;
  fi
  echo "▸ no universal commercial runtime SDK selected; commercial composition remains locked"
fi
SC_MAC_GUI_COMPOSITION="$GUI_COMPOSITION" \
  "$REPOSITORY_ROOT/tools/with-apple-toolchain.sh" xcrun swift build --disable-sandbox \
    -c release --arch arm64 --arch x86_64 --product "$GUI_PRODUCT" \
    "${DEBUG_INFO_ARGS[@]}"
if [[ -n "$RUNTIME_SDK_LIBRARY_PATH" ]]; then
  [[ "$SIGNING_MODE" == apple-team ]] || {
    print -u2 -- 'mac_runtime_sdk_requires_apple_team_signature'; exit 1;
  }
  [[ -n "$SIGN_ENTITLEMENTS" && -f "$SIGN_ENTITLEMENTS" && ! -L "$SIGN_ENTITLEMENTS" ]] || {
    print -u2 -- 'mac_runtime_sdk_requires_product_keychain_entitlements'; exit 1;
  }
  [[ -n "$PROVISIONING_PROFILE" && -f "$PROVISIONING_PROFILE" &&
     ! -L "$PROVISIONING_PROFILE" ]] || {
    print -u2 -- 'mac_runtime_sdk_requires_provisioning_profile'; exit 1;
  }
  /usr/bin/security cms -D -i "$PROVISIONING_PROFILE" 2>/dev/null | \
    /usr/bin/python3 "$REPOSITORY_ROOT/tools/check-mac-runtime-signing.py" \
      --entitlements "$SIGN_ENTITLEMENTS" --bundle-id "$BUNDLE_ID" \
      --keychain-mode "$KEYCHAIN_MODE" || exit 1
fi

# Each physical product receives a matching path, display name, executable, bundle id and edition.
echo "▸ assembling $APP (edition=$PRODUCT_EDITION name=$DISPLAY_NAME id=$BUNDLE_ID)"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
# Xcode-backed SwiftPM changed its product directory from `.build/apple` to `.build/out`
# on current Xcode releases. Prefer the historical location, then the current product path;
# the executable itself is identical and remains the output of the universal build above.
PRODUCT_BINARY=".build/apple/Products/Release/$GUI_PRODUCT"
[[ -f "$PRODUCT_BINARY" ]] || PRODUCT_BINARY=".build/out/Products/Release/$GUI_PRODUCT"
[[ -f "$PRODUCT_BINARY" ]] || {
  echo "error: release $GUI_PRODUCT binary was not produced" >&2
  exit 1
}
cp "$PRODUCT_BINARY" "$APP/Contents/MacOS/$EXECUTABLE_NAME"
echo "▸ app binary archs: $(lipo -archs "$APP/Contents/MacOS/$EXECUTABLE_NAME" 2>/dev/null || echo '?')"
cp app/Info.plist "$APP/Contents/Info.plist"
[[ -f "$COMMERCIAL_LICENSE_CONFIG" ]] || {
  echo "error: commercial license config missing: $COMMERCIAL_LICENSE_CONFIG" >&2
  exit 1
}
cp "$COMMERCIAL_LICENSE_CONFIG" "$APP/Contents/Resources/commercial-license-config.json"
if [[ -n "$COMMERCIAL_RUNTIME_CONFIG" ]]; then
  cp "$COMMERCIAL_RUNTIME_CONFIG" "$APP/Contents/Resources/commercial-runtime-config.json"
fi
if [[ -n "$RUNTIME_SDK_LIBRARY_PATH" ]]; then
  cp "$PROVISIONING_PROFILE" "$APP/Contents/embedded.provisionprofile"
fi
plutil -replace CFBundleName -string "$APP_NAME" "$APP/Contents/Info.plist"
plutil -replace CFBundleDisplayName -string "$DISPLAY_NAME" "$APP/Contents/Info.plist"
plutil -replace CFBundleIdentifier -string "$BUNDLE_ID" "$APP/Contents/Info.plist"
plutil -replace CFBundleExecutable -string "$EXECUTABLE_NAME" "$APP/Contents/Info.plist"
plutil -replace CFBundleShortVersionString -string "$SHORT_VERSION" "$APP/Contents/Info.plist"
plutil -replace CFBundleVersion -string "$BUILD_VERSION" "$APP/Contents/Info.plist"
plutil -replace SuperconnectEdition -string "$PRODUCT_EDITION" "$APP/Contents/Info.plist"
plutil -replace SuperconnectKeychainSharingMode -string "$KEYCHAIN_MODE" "$APP/Contents/Info.plist"
# Signed build provenance lets the preview packager reject an old executable paired with current
# source gates. A dirty tracked worktree remains buildable for development, but cannot be certified
# as a current preview artifact.
BUILD_GIT_COMMIT="$(/usr/bin/git -C "$REPOSITORY_ROOT" rev-parse --verify HEAD)"
(( ${#BUILD_GIT_COMMIT} == 40 )) && [[ "$BUILD_GIT_COMMIT" != *[^0-9a-f]* ]] || {
  echo "error: cannot bind a full source commit into the app" >&2
  exit 1
}
BUILD_GIT_DIRTY=false
[[ -z "$(/usr/bin/git -C "$REPOSITORY_ROOT" status --porcelain --untracked-files=no)" ]] || \
  BUILD_GIT_DIRTY=true
plutil -remove SuperconnectBuildGitCommit "$APP/Contents/Info.plist" 2>/dev/null || true
plutil -insert SuperconnectBuildGitCommit -string "$BUILD_GIT_COMMIT" "$APP/Contents/Info.plist"
plutil -remove SuperconnectBuildGitDirty "$APP/Contents/Info.plist" 2>/dev/null || true
plutil -insert SuperconnectBuildGitDirty -bool "$BUILD_GIT_DIRTY" "$APP/Contents/Info.plist"
# Advisory UI metadata only. Authorization continues to come exclusively from Apple's preflight APIs;
# no runtime security decision may trust this value. It is embedded before signing so it describes the
# exact identity mode used for this artifact and cannot be changed without invalidating the signature.
plutil -remove SuperconnectSigningMode "$APP/Contents/Info.plist" 2>/dev/null || true
plutil -insert SuperconnectSigningMode -string "$SIGNING_MODE" "$APP/Contents/Info.plist"
for release_key in SuperconnectReleaseRoles SuperconnectReleaseCapabilities \
  SuperconnectReleasePrivateMarkers; do
  plutil -remove "$release_key" "$APP/Contents/Info.plist" 2>/dev/null || true
done
plutil -insert SuperconnectReleaseRoles -json "$RELEASE_ROLES_JSON" "$APP/Contents/Info.plist"
plutil -insert SuperconnectReleaseCapabilities -json "$RELEASE_CAPABILITIES_JSON" \
  "$APP/Contents/Info.plist"
plutil -insert SuperconnectReleasePrivateMarkers -json "$RELEASE_PRIVATE_MARKERS_JSON" \
  "$APP/Contents/Info.plist"
plutil -remove SuperconnectSharedKeychainAccessGroup "$APP/Contents/Info.plist" 2>/dev/null || true
if [[ "$KEYCHAIN_MODE" == shared ]]; then
  plutil -insert SuperconnectSharedKeychainAccessGroup -string "$SHARED_KEYCHAIN_GROUP" \
    "$APP/Contents/Info.plist"
fi
cp app/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"   # constellation icon (matches the tablet)

# Bundle HDC (+ its matching libusb) so the app is self-contained. The checked-in x86_64 build is
# preferred on Intel; a local DevEco SDK supplies arm64. Keeping separate per-arch directories avoids
# loading an incompatible helper on either architecture.
HDC_RESOURCE_ROOT="$APP/Contents/Resources/hdc"
bundle_hdc_arch() {
  local arch="$1" src="$2" description="$3"
  [ -x "$src/hdc" ] || return 1

  local hdc_archs="$(lipo -archs "$src/hdc" 2>/dev/null || true)"
  case "$hdc_archs" in
    *"$arch"*) ;;
    *) echo "error: $description HDC does not contain $arch (found: ${hdc_archs:-unknown})" >&2; exit 1 ;;
  esac

  if otool -L "$src/hdc" | grep -q 'libusb_shared.dylib'; then
    [ -f "$src/libusb_shared.dylib" ] || {
      echo "error: $description HDC requires libusb_shared.dylib" >&2
      exit 1
    }
    local usb_archs="$(lipo -archs "$src/libusb_shared.dylib" 2>/dev/null || true)"
    case "$usb_archs" in
      *"$arch"*) ;;
      *) echo "error: $description libusb does not contain $arch (found: ${usb_archs:-unknown})" >&2; exit 1 ;;
    esac
  fi

  mkdir -p "$HDC_RESOURCE_ROOT/$arch"
  cp "$src/hdc" "$HDC_RESOURCE_ROOT/$arch/"
  [ -f "$src/libusb_shared.dylib" ] && cp "$src/libusb_shared.dylib" "$HDC_RESOURCE_ROOT/$arch/"
  echo "▸ bundled $description HDC for $arch"
}

VENDORED_HDC="$PWD/vendor/hdc"
for arch in arm64 x86_64; do
  [ -x "$VENDORED_HDC/$arch/hdc" ] && bundle_hdc_arch "$arch" "$VENDORED_HDC/$arch" "vendored"
done

HDC_SRC=""
for d in \
  "/Applications/DevEco-Studio.app/Contents/sdk/default/openharmony/toolchains" \
  "/Applications/DevEco-Studio.app/Contents/tools/hdc" \
  "$HOME/command-line-tools/sdk/default/openharmony/toolchains"; do
  [ -x "$d/hdc" ] && { HDC_SRC="$d"; break; }
done
if [ -n "$HDC_SRC" ]; then
  for arch in arm64 x86_64; do
    [ -x "$HDC_RESOURCE_ROOT/$arch/hdc" ] && continue
    HDC_ARCHS="$(lipo -archs "$HDC_SRC/hdc" 2>/dev/null || true)"
    case "$HDC_ARCHS" in *"$arch"*) bundle_hdc_arch "$arch" "$HDC_SRC" "DevEco" ;; esac
  done
fi

[ -x "$HDC_RESOURCE_ROOT/arm64/hdc" ] || echo "⚠️  arm64 HDC missing — Apple Silicon needs a system HDC"
[ -x "$HDC_RESOURCE_ROOT/x86_64/hdc" ] || echo "⚠️  x86_64 HDC missing — Intel needs a system HDC"

if [ -d "$VENDORED_HDC/licenses" ]; then
  mkdir -p "$APP/Contents/Resources/ThirdPartyNotices/hdc"
  cp "$VENDORED_HDC/licenses/"*.txt "$APP/Contents/Resources/ThirdPartyNotices/hdc/"
fi
if [ -n "$HDC_SRC" ] && [ -f "$HDC_SRC/NOTICE.txt" ]; then
  mkdir -p "$APP/Contents/Resources/ThirdPartyNotices/hdc"
  cp "$HDC_SRC/NOTICE.txt" "$APP/Contents/Resources/ThirdPartyNotices/hdc/DEVECO-SDK-NOTICE.txt"
fi

# Bundle adb (Android wired bridge) so Android tablets work self-contained too. Google's platform-tools
# adb is a UNIVERSAL macOS binary (arm64+x86_64) and freely redistributable, so a single flat copy at
# Resources/adb/adb serves both arches (AdbTool looks there first, then a system adb).
ADB_SRC=""
for a in \
  "$HOME/Library/Android/sdk/platform-tools/adb" \
  "/opt/homebrew/bin/adb" "/usr/local/bin/adb" "$(command -v adb 2>/dev/null)"; do
  [ -x "$a" ] && { ADB_SRC="$a"; break; }
done
if [ -n "$ADB_SRC" ]; then
  mkdir -p "$APP/Contents/Resources/adb"
  cp "$ADB_SRC" "$APP/Contents/Resources/adb/adb"
  echo "▸ bundled adb from $ADB_SRC (archs: $(lipo -archs "$ADB_SRC" 2>/dev/null || echo '?')) → Resources/adb/"
else
  echo "ℹ️  adb NOT found — Android-wired needs a system adb at runtime (install Android platform-tools)."
  echo "    Wireless to Android works without adb; drop platform-tools' adb into Resources/adb/ to self-contain."
fi

# --deep signs the bundled hdc/adb + libusb too. Shared mode receives its explicit group-bearing
# entitlements; Runtime-enabled product-isolated builds receive only their profile-authorized
# app/team identity so the Data Protection Keychain remains private to this product.
SIGN_ARGS=(--force --deep --sign "$SIGN_IDENTITY")
[[ -n "$SIGN_KEYCHAIN" ]] && SIGN_ARGS+=(--keychain "$SIGN_KEYCHAIN")
[[ -n "$SIGN_ENTITLEMENTS" ]] && SIGN_ARGS+=(--entitlements "$SIGN_ENTITLEMENTS")
(( DIST == 0 )) || SIGN_ARGS+=(--options runtime --timestamp)
/usr/bin/codesign "${SIGN_ARGS[@]}" "$APP"
"$REPOSITORY_ROOT/tools/check-mac-release-identities.sh" --single "$APP" standard
if (( DIST == 1 )); then
  CERT_DIR="$(mktemp -d "${TMPDIR:-/tmp}/sc-mac-release-cert.XXXXXX")"
  (cd "$CERT_DIR" && /usr/bin/codesign -d --extract-certificates "$APP")
  [[ -f "$CERT_DIR/codesign0" && ! -L "$CERT_DIR/codesign0" ]] || {
    rm -rf "$CERT_DIR"
    print -u2 -- 'mac_formal_leaf_certificate_missing'; exit 1
  }
  ACTUAL_SIGNER_SHA256="$(/usr/bin/shasum -a 256 "$CERT_DIR/codesign0" | /usr/bin/awk '{print $1}')"
  rm -rf "$CERT_DIR"
  [[ "$ACTUAL_SIGNER_SHA256" == "$SC_MAC_EXPECTED_SIGNER_SHA256" ]] || {
    print -u2 -- 'mac_formal_signer_sha256_mismatch'; exit 1
  }
fi

echo "✓ built $APP (signed: $SIGN_IDENTITY; signing-mode: $SIGNING_MODE; keychain-mode: $KEYCHAIN_MODE)"
if [[ "$SIGN_IDENTITY" == "$CN" ]]; then
  echo "  Grant Screen Recording + Accessibility ONCE; the stable local signature survives rebuilds."
fi

if [[ $DIST == 1 ]]; then
  echo "▸ packaging notarization upload zip…"
  # This archive is the upload input. The formal wrapper recreates a final archive after stapling.
  APP_DIR="$(dirname "$APP")"; APP_BASE="$(basename "$APP")"
  ( cd "$APP_DIR" && rm -f "$APP_BASE.zip" && /usr/bin/ditto -c -k --keepParent "$APP_BASE" "$APP_BASE.zip" )
  echo "✓ notarization upload: $APP_DIR/$APP_BASE.zip"
  echo "  This pre-staple archive is not a public release artifact."
fi
