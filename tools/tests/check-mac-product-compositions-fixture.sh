#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
CHECKER="$ROOT/tools/check-mac-product-compositions.sh"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/sc-mac-product-symbols.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT
export SC_MAC_PRODUCT_COMPOSITION_TEST_FIXTURE=symbol-surface-v1

CONTROL_SYMBOLS=(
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
    # A marker archive suffices to inspect SwiftPM's dependency graph without a native build.
    mkdir -p "$WORK/core"
    : > "$WORK/core/libsuperconnect_core.a"
    env SC_MAC_GUI_COMPOSITION=standard SC_MAC_CORE_FFI_LIBRARY_PATH="$WORK/core" \
        "$ROOT/tools/with-apple-toolchain.sh" xcrun swift package --disable-sandbox \
        --package-path "$ROOT/mac" dump-package > "$WORK/package.json"
    python3 "$ROOT/tools/check-mac-wire-source-closure.py" \
        "$WORK/package.json" superconnect-app-standard >/dev/null
    python3 - "$WORK/package.json" "$WORK/invalid.json" <<'GRAPH'
import json
import sys

source, destination = sys.argv[1:]
package = json.loads(open(source, encoding="utf-8").read())
app = next(target for target in package["targets"] if target["name"] == "superconnect-app-standard")
app["dependencies"].append({"byName": ["superconnect-probe", None]})
with open(destination, "w", encoding="utf-8") as output:
    json.dump(package, output)
GRAPH
    expect_failure "standard_dependency_closure_mismatch" \
        python3 "$ROOT/tools/check-mac-wire-source-closure.py" \
        "$WORK/invalid.json" superconnect-app-standard
    printf 'ok: Mac source closure rejects an unrelated executable dependency\n'
fi
