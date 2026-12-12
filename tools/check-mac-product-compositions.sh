#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
MAC="$ROOT/mac"
PRODUCT=superconnect-app-standard

mac_standard_required_symbols() {
    printf '%s\n' \
        _sc_mac_standard_composition_v1 \
        _sc_mac_pairing_platform_marker _sc_mac_rust_wire_active_marker \
        _sc_core_abi_identity_v1 _sc_frame_encode_v1 \
        _sc_capability_intent_wire_encode_v2 _sc_capability_intent_wire_decode_v2 \
        _sc_capability_intent_profile_wire_encode_v2 _sc_capability_intent_profile_wire_decode_v2 \
        _sc_capability_wire_encode_v1 _sc_capability_wire_decode_v1 \
        _sc_auth_wire_encode_v1 _sc_auth_wire_decode_v1 \
        _sc_video_config_wire_encode_v1 _sc_video_config_wire_decode_v1 \
        _sc_control_envelope_decode_v1 _sc_control_caps_update_wire_decode_v1 \
        _sc_control_text_wire_decode_v1 _sc_control_video_epoch_wire_encode_v1 \
        _sc_mac_rust_auth_active_marker \
        _sc_mac_rust_session_active_marker _sc_mac_rust_secure_connection_active_marker \
        _sc_secure_connection_new_v1 _sc_secure_connection_free_v1 \
        _sc_secure_connection_observe_record_version_v1 \
        _sc_secure_connection_apply_session_v1 \
        _sc_secure_connection_record_material_prepared_v1 \
        _sc_secure_connection_records_activated_v1 _sc_secure_connection_pop_effect_v1 \
        _sc_secure_connection_snapshot_v1 _sc_secure_connection_seal_frame_v1 \
        _sc_secure_connection_push_v1 _sc_secure_connection_next_inbound_v1 \
        _sc_secure_connection_consume_inbound_v1 _sc_mac_rust_capability_active_marker \
        _sc_mac_rust_source_lifecycle_active_marker \
        _sc_mac_rust_media_recovery_active_marker _sc_mac_media_recovery_driver_active_marker \
        _sc_mac_private_reverse_sink_marker _sc_mac_private_receiver_presentation_active_marker_v1
}

require_mac_standard_symbols() {
    local symbols="$1" symbol
    while IFS= read -r symbol; do
        grep -Fxq "$symbol" "$symbols" || {
            printf 'mac_standard_symbol_missing: %s\n' "$symbol" >&2
            return 1
        }
    done < <(mac_standard_required_symbols)
}

# The fixture-only entry points need both an explicit argument and an explicit sentinel.
# Normal artifact gates invoke this script without arguments and can never enter this path.
if [[ "${SC_MAC_PRODUCT_COMPOSITION_TEST_FIXTURE:-}" == "symbol-surface-v1" ]]; then
    case "${1:-}" in
        --test-list-required-symbols)
            [[ "$#" == 1 ]] || exit 64
            mac_standard_required_symbols
            exit 0
            ;;
        --test-verify-required-symbols)
            [[ "$#" == 2 && -f "$2" ]] || exit 64
            require_mac_standard_symbols "$2"
            exit 0
            ;;
    esac
fi
[[ "$#" == 0 ]] || {
    printf 'usage: check-mac-product-compositions.sh\n' >&2
    exit 64
}

work="$(mktemp -d "${TMPDIR:-/tmp}/sc-mac-standard.XXXXXX")"
trap 'rc=$?; rm -rf "$work"; exit "$rc"' EXIT
for removed in \
    "$MAC/build-free-app.sh" "$MAC/build-vip-app.sh" "$MAC/build-release-pair.sh" \
    "$MAC/Sources/superconnect-app-free-composition" \
    "$MAC/Sources/superconnect-app-vip-composition" \
    "$MAC/Sources/SuperconnectPrivateEntitlement"; do
    test ! -e "$removed" || { printf 'mac_legacy_product_path_present: %s\n' "$removed" >&2; exit 1; }
done

grep -Fq 'PortableSecureConnectionRuntime' \
    "$MAC/Sources/SuperconnectCore/RustInitiatorSessionDriver.swift" || {
    printf 'mac_secure_connection_runtime_not_consumed\n' >&2; exit 1; }
for source in \
    "$MAC/Sources/SuperconnectCore/RustInitiatorSessionDriver.swift" \
    "$MAC/Sources/SuperconnectCore/Session.swift" \
    "$MAC/Sources/SuperconnectCore/Session+RustActive.swift"; do
    ! grep -Fq 'PortableRecordRuntime' "$source" || {
        printf 'mac_platform_owned_secure_composition_remains: %s\n' "$source" >&2; exit 1; }
done

export SC_MAC_CORE_FFI_LIBRARY_PATH="$("$ROOT/tools/build-mac-core-ffi.sh" --host)"
swift_package=("$ROOT/tools/with-apple-toolchain.sh" xcrun swift package --disable-sandbox)
swift_build=("$ROOT/tools/with-apple-toolchain.sh" xcrun swift build --disable-sandbox)
xcrun=("$ROOT/tools/with-apple-toolchain.sh" xcrun)
package_json="$work/standard-package.json"
env -u SC_MAC_GUI_COMPOSITION "${swift_package[@]}" --package-path "$MAC" dump-package > "$package_json"
SC_MAC_GUI_COMPOSITION=standard "${swift_package[@]}" --package-path "$MAC" dump-package \
    > "$work/explicit-standard-package.json"
cmp -s "$package_json" "$work/explicit-standard-package.json" || {
    printf 'mac_default_and_standard_graph_differ\n' >&2; exit 1; }
if SC_MAC_GUI_COMPOSITION=free "${swift_package[@]}" --package-path "$MAC" dump-package \
    > /dev/null 2> "$work/legacy.log"; then
    printf 'mac_legacy_product_graph_accepted\n' >&2; exit 1
fi
grep -Fq 'SC_MAC_GUI_COMPOSITION must be standard or unset' "$work/legacy.log" || {
    printf 'mac_legacy_product_graph_diagnostic_missing\n' >&2; exit 1; }
if SC_MAC_CORE_FFI_LIBRARY_PATH="$work/missing" "${swift_package[@]}" \
    --package-path "$MAC" dump-package > /dev/null 2> "$work/missing.log"; then
    printf 'mac_standard_graph_accepted_missing_rust_core\n' >&2; exit 1
fi
grep -Fq "mac_canonical_rust_core_required: $work/missing/libsuperconnect_core.a" \
    "$work/missing.log" || { printf 'mac_missing_core_diagnostic_missing\n' >&2; exit 1; }
python3 "$ROOT/tools/check-mac-wire-source-closure.py" "$package_json" "$PRODUCT"

scratch="$work/build"
link_map="$work/standard.linkmap"
build_log="$work/standard-build.log"
if ! SC_MAC_GUI_COMPOSITION=standard "${swift_build[@]}" --package-path "$MAC" \
    --scratch-path "$scratch" --configuration release --product "$PRODUCT" \
    -Xlinker -map -Xlinker "$link_map" >"$build_log" 2>&1; then
    grep -Fq 'GenerateDSYMFile' "$build_log" && grep -Fq 'Operation not permitted' "$build_log" || {
        cat "$build_log" >&2; exit 1; }
    bin_path="$(SC_MAC_GUI_COMPOSITION=standard "${swift_build[@]}" --package-path "$MAC" \
        --scratch-path "$scratch" --configuration release --show-bin-path)"
    executable="$bin_path/$PRODUCT"
    test -x "$executable" || { cat "$build_log" >&2; exit 1; }
    "${xcrun[@]}" dsymutil "$executable" -o "$executable.dSYM"
fi
bin_path="$(SC_MAC_GUI_COMPOSITION=standard "${swift_build[@]}" --package-path "$MAC" \
    --scratch-path "$scratch" --configuration release --show-bin-path)"
executable="$bin_path/$PRODUCT"
test -x "$executable" && test -s "$link_map" || {
    printf 'mac_standard_product_artifact_missing\n' >&2; exit 1; }
symbols="$work/standard.symbols"
demangled="$work/standard.demangled"
"${xcrun[@]}" nm -gjU "$executable" > "$symbols"
"${xcrun[@]}" swift-demangle < "$symbols" > "$demangled"

require_mac_standard_symbols "$symbols"
"$ROOT/tools/check-mac-private-product-boundary.sh" "$ROOT" "$symbols" "$demangled" "$link_map"
for forbidden in \
    _sc_core_test_panic_v1 _sc_commercial_grant_verify_v1 _sc_commercial_sdk_abi_version_v1 \
    _sc_mac_private_device_local_entitlement_marker _sc_mac_baseline_composition_marker \
    _sc_mac_baseline_entitlement_marker; do
    ! grep -Fxq "$forbidden" "$symbols" || {
        printf 'mac_standard_forbidden_symbol_present: %s\n' "$forbidden" >&2; exit 1; }
done
for forbidden in TierBadge PaywallCard DeviceLocalEntitlementProvider FreeEntitlementProvider \
    SwiftFrameCodecCompatibilityOracle; do
    ! grep -Fq "$forbidden" "$demangled" || {
        printf 'mac_standard_forbidden_type_present: %s\n' "$forbidden" >&2; exit 1; }
done
for required in MacPrivateReceiverService; do
    grep -Fq "$required" "$demangled" || {
        printf 'mac_standard_receiver_type_missing: %s\n' "$required" >&2; exit 1; }
done
grep -Fq 'libsuperconnect_core.a' "$link_map" || {
    printf 'mac_standard_rust_archive_missing_from_link_map\n' >&2; exit 1; }
grep -Fq 'SuperconnectPrivateReverseSink' "$link_map" || {
    printf 'mac_standard_secure_receiver_missing_from_link_map\n' >&2; exit 1; }

permission_report="$work/permission-observation.json"
"$executable" --superconnect-permission-observe-v1 > "$permission_report"
python3 - "$permission_report" "$executable" <<'PY'
import json
import pathlib
import sys

report = json.loads(pathlib.Path(sys.argv[1]).read_text(encoding="utf-8"))
if report.get("contract") != "superconnect.mac-permission-observation-v1":
    raise SystemExit("mac_permission_observer_contract_invalid")
for field in ("screenRecording", "accessibility"):
    if type(report.get(field)) is not bool:
        raise SystemExit(f"mac_permission_observer_boolean_invalid:{field}")
if report.get("processContext") != "unverified-parent-process":
    raise SystemExit("mac_permission_observer_direct_context_invalid")
if report.get("permissionValuesAuthoritative") is not False:
    raise SystemExit("mac_permission_observer_direct_values_claim_authority")
if report.get("screenRecording") or report.get("accessibility"):
    raise SystemExit("mac_permission_observer_direct_values_not_fail_closed")
if report.get("signingMode") not in {"ad-hoc", "local-self-signed", "apple-team", "unknown"}:
    raise SystemExit("mac_permission_observer_signing_mode_invalid")
observed_path = report.get("executablePath")
if not isinstance(observed_path, str) or not pathlib.Path(observed_path).is_file():
    raise SystemExit("mac_permission_observer_executable_identity_missing")
if not pathlib.Path(observed_path).samefile(pathlib.Path(sys.argv[2])):
    raise SystemExit("mac_permission_observer_executable_identity_invalid")
PY
set +e
"$executable" --superconnect-permission-observe-v1=invalid > /dev/null 2>&1
permission_invalid_status=$?
set -e
[[ "$permission_invalid_status" == 64 ]] || {
    printf 'mac_permission_observer_malformed_request_not_rejected: %s\n' \
        "$permission_invalid_status" >&2
    exit 1
}

"$ROOT/tools/check-mac-core-abi-behavior.sh" "$executable" "$(uname -m)"
printf 'ok: sole Mac Standard links canonical Rust source/receiver with authenticated records\n'
printf 'ok: Mac direct-launch permission observer is identity-bound and non-authoritative\n'
