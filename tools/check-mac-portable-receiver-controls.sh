#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
MODE="${1:-full}"
if [[ "$MODE" != "full" && "$MODE" != "--structure-only" ]]; then
    printf 'usage: %s [--structure-only]\n' "$0" >&2
    exit 64
fi

sources=(
    "$ROOT/mac/Sources/SuperconnectCore/PortableReceiverControlError.swift"
    "$ROOT/mac/Sources/SuperconnectCore/PortableListenerLifecycleModels.swift"
    "$ROOT/mac/Sources/SuperconnectCore/PortableListenerLifecycleRuntime.swift"
    "$ROOT/mac/Sources/SuperconnectCore/PortableAdmissionModels.swift"
    "$ROOT/mac/Sources/SuperconnectCore/PortableAdmissionRuntime.swift"
)
for source in "${sources[@]}"; do
    test -f "$source" || {
        printf 'mac_portable_receiver_control_source_missing: %s\n' "$source" >&2
        exit 1
    }
    lines="$(wc -l < "$source" | tr -d '[:space:]')"
    if (( lines > 500 )); then
        printf 'mac_portable_receiver_control_source_oversized: %s:%s\n' "$source" "$lines" >&2
        exit 1
    fi
done

forbidden='import (AppKit|SwiftUI|Network|Combine|Security)|NW(Connection|Endpoint|Listener|Path)|DispatchQueue|OperationQueue|URLSession|UserDefaults|Keychain|Entitlement|(^|[^A-Za-z])async([^A-Za-z]|$)|(^|[^A-Za-z])await([^A-Za-z]|$)'
if rg -n "$forbidden" "${sources[@]}"; then
    printf 'mac_portable_receiver_control_platform_dependency_present\n' >&2
    exit 1
fi
private_connections="$(rg -l 'Portable(ListenerLifecycle|Admission)Runtime' \
    "$ROOT/mac/Sources/SuperconnectPrivateReverseSink" || true)"
expected_connection="$ROOT/mac/Sources/SuperconnectPrivateReverseSink/ReceiverTransportRuntime.swift"
if [[ "$private_connections" != "$expected_connection" ]]; then
    printf 'mac_portable_receiver_control_connection_escape: %s\n' "$private_connections" >&2
    exit 1
fi
printf 'ok: Mac portable receiver controls are value-only, atomic, and owned only by the private transport\n'

if [[ "$MODE" == "full" ]]; then
    export SC_MAC_CORE_FFI_LIBRARY_PATH="$("$ROOT/tools/build-mac-core-ffi.sh" --host)"
    "$ROOT/tools/with-apple-toolchain.sh" xcrun swift test \
        --package-path "$ROOT/mac" \
        --scratch-path "$ROOT/.build/mac-portable-receiver-controls-active" \
        --filter 'PortableListenerLifecycleRuntimeTests|PortableAdmissionRuntimeTests'
    printf 'ok: Mac listener/admission wrappers preserve active Rust reducer behavior\n'
fi
