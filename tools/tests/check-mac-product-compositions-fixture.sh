#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
CHECKER="$ROOT/tools/check-mac-product-compositions.sh"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/sc-mac-product-symbols.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT
export SC_MAC_PRODUCT_COMPOSITION_TEST_FIXTURE=symbol-surface-v1

CONTROL_SYMBOLS=(
    _sc_commercial_grant_verify_v1
    _sc_commercial_client_verify_cached_license_v2
    _sc_control_envelope_decode_v1
    _sc_control_caps_update_wire_decode_v1
    _sc_control_text_wire_decode_v1
    _sc_control_video_epoch_wire_encode_v1
)

expect_failure() {
    local expected="$1"
    shift
    local output rc=0
    output="$("$@" 2>&1)" || rc=$?
    [[ "$rc" -ne 0 && "$output" == *"$expected"* ]] || {
        printf 'mac_product_symbol_fixture_false_green: %s\n' "$expected" >&2
        return 1
    }
}

"$CHECKER" --test-list-required-symbols > "$WORK/good.symbols"
"$CHECKER" --test-verify-required-symbols "$WORK/good.symbols"

for symbol in "${CONTROL_SYMBOLS[@]}"; do
    grep -Fxv "$symbol" "$WORK/good.symbols" > "$WORK/missing.symbols"
    expect_failure "mac_standard_symbol_missing: $symbol" \
        "$CHECKER" --test-verify-required-symbols "$WORK/missing.symbols"

    sed "s/^${symbol}$/${symbol}_spoof/" "$WORK/good.symbols" > "$WORK/spoof.symbols"
    expect_failure "mac_standard_symbol_missing: $symbol" \
        "$CHECKER" --test-verify-required-symbols "$WORK/spoof.symbols"
done

printf 'ok: Mac Standard CONTROL symbol surface rejects every missing or spoofed dependency\n'

if [[ "$(uname -s)" != "Darwin" ]]; then
    printf 'NOT_APPLICABLE: Mac SwiftPM source-closure graph requires the Darwin toolchain\n'
else
    # Exercise the real SwiftPM dump-package graph in both commercial-runtime SDK modes. The marker
    # archives are sufficient for Package.swift's existence-based graph selection; no native build or
    # SDK code is loaded by this focused source-closure regression.
    GRAPH_WORK="$WORK/source-closure"
    mkdir -p "$GRAPH_WORK/core" "$GRAPH_WORK/commercial" \
        "$GRAPH_WORK/sdk/lib" "$GRAPH_WORK/sdk/include" \
        "$GRAPH_WORK/disabled/lib" "$GRAPH_WORK/disabled/include"
    : > "$GRAPH_WORK/core/libsuperconnect_core.a"
    : > "$GRAPH_WORK/commercial/libsuperconnect_commercial.a"
    : > "$GRAPH_WORK/sdk/lib/libcommercial_sdk_ffi.a"
    cp "$ROOT/commercial/sdk/include/commercial_sdk.h" "$GRAPH_WORK/sdk/include/commercial_sdk.h"

    dump_graph() {
        local label="$1" runtime_library="$2" runtime_include="$3"
        env SC_MAC_GUI_COMPOSITION=standard \
            SC_MAC_CORE_FFI_LIBRARY_PATH="$GRAPH_WORK/core" \
            SC_MAC_COMMERCIAL_FFI_LIBRARY_PATH="$GRAPH_WORK/commercial" \
            SC_MAC_COMMERCIAL_RUNTIME_SDK_LIBRARY_PATH="$runtime_library" \
            SC_MAC_COMMERCIAL_RUNTIME_SDK_INCLUDE_PATH="$runtime_include" \
            "$ROOT/tools/with-apple-toolchain.sh" xcrun swift package --disable-sandbox \
            --package-path "$ROOT/mac" dump-package > "$GRAPH_WORK/$label.json"
    }

    dump_graph enabled "$GRAPH_WORK/sdk/lib" "$GRAPH_WORK/sdk/include"
    dump_graph disabled "$GRAPH_WORK/disabled/lib" "$GRAPH_WORK/disabled/include"
    python3 "$ROOT/tools/check-mac-wire-source-closure.py" \
        "$GRAPH_WORK/enabled.json" superconnect-app-standard >/dev/null
    python3 "$ROOT/tools/check-mac-wire-source-closure.py" \
        "$GRAPH_WORK/disabled.json" superconnect-app-standard >/dev/null
    python3 - "$GRAPH_WORK/enabled.json" "$GRAPH_WORK/invalid-enabled.json" <<'PY'
import json
import sys

source, destination = sys.argv[1:]
package = json.loads(open(source, encoding="utf-8").read())
runtime = next(target for target in package["targets"]
               if target["name"] == "SuperconnectCommercialRuntimeFFI")
runtime["path"] = "Sources/UnexpectedCommercialRuntimeFFI"
with open(destination, "w", encoding="utf-8") as output:
    json.dump(package, output)
PY
    expect_failure "standard_commercial_runtime_target_definition_mismatch" \
        python3 "$ROOT/tools/check-mac-wire-source-closure.py" \
        "$GRAPH_WORK/invalid-enabled.json" superconnect-app-standard
    printf 'ok: Mac source closure accepts the SDK-enabled and SDK-absent Standard SwiftPM graphs\n'
    printf 'ok: Mac source closure rejects a non-canonical commercial runtime target\n'
fi
