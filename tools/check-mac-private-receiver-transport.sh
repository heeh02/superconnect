#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
MODE="${1:-full}"
if [[ "$MODE" != "full" && "$MODE" != "--structure-only" ]]; then
    printf 'usage: %s [--structure-only]\n' "$0" >&2
    exit 64
fi

SOURCE="$ROOT/mac/Sources/SuperconnectPrivateReverseSink"
sources=(
    "$SOURCE/ReceiverTransportModels.swift"
    "$SOURCE/ReceiverTransportRuntime.swift"
    "$SOURCE/ReceiverTransportRuntimeListener.swift"
    "$SOURCE/ReceiverTransportRuntimeAdmission.swift"
    "$SOURCE/ReceiverTransportRuntimeState.swift"
    "$SOURCE/ReceiverTransportSocketDriver.swift"
    "$SOURCE/ReceiverTransportTimerDriver.swift"
    "$SOURCE/MacPrivateReceiverNetworkObserverModels.swift"
    "$SOURCE/MacPrivateReceiverNetworkObserver.swift"
    "$SOURCE/MacPrivateReceiverWirelessServiceAdapter.swift"
    "$SOURCE/NWPrivateReceiverNetworkPathMonitor.swift"
)
for source in "${sources[@]}"; do
    test -f "$source" || {
        printf 'mac_private_receiver_transport_source_missing: %s\n' "$source" >&2
        exit 1
    }
    lines="$(wc -l < "$source" | tr -d '[:space:]')"
    if (( lines > 500 )); then
        printf 'mac_private_receiver_transport_source_oversized: %s:%s\n' "$source" "$lines" >&2
        exit 1
    fi
done

if [[ -e "$SOURCE/ReceiverListener.swift" ]]; then
    printf 'mac_private_receiver_transport_legacy_facade_present\n' >&2
    exit 1
fi
if [[ -e "$ROOT/mac/Sources/SuperconnectConsumer" ]] || \
    rg -Fq 'name: "SuperconnectConsumer",' "$ROOT/mac/Package.swift"
then
    printf 'mac_private_receiver_transport_empty_reexport_target_present\n' >&2
    exit 1
fi

network_imports="$(rg -l '^import Network$' "$SOURCE" | LC_ALL=C sort || true)"
expected_network_imports="$SOURCE/NWPrivateReceiverNetworkPathMonitor.swift
$SOURCE/ReceiverTransportSocketDriver.swift"
if [[ "$network_imports" != "$expected_network_imports" ]]; then
    printf 'mac_private_receiver_transport_network_escape: %s\n' "$network_imports" >&2
    exit 1
fi
for portable in PortableListenerLifecycleRuntime PortableAdmissionRuntime; do
    rg -Fq "$portable" "$SOURCE/ReceiverTransportRuntime.swift" || {
        printf 'mac_private_receiver_transport_portable_owner_missing: %s\n' "$portable" >&2
        exit 1
    }
done
if rg -n 'import (AppKit|SwiftUI)|Portable(Session|ReceiverProgress)|VideoDecoder|ReceiverWindow|ReceiverVideoView' \
    "${sources[@]}"; then
    printf 'mac_private_receiver_transport_scope_escape\n' >&2
    exit 1
fi
rg -Fq '.linkedFramework("Network")' "$ROOT/mac/Package.swift" || {
    printf 'mac_private_receiver_transport_network_link_missing\n' >&2
    exit 1
}
printf 'ok: Mac private receiver transport isolates Network.framework and has one portable serial owner\n'
printf 'ok: production acceptance remains pending until an explicit authentication completion\n'

if [[ "$MODE" == "full" ]]; then
    export CLANG_MODULE_CACHE_PATH="${CLANG_MODULE_CACHE_PATH:-$ROOT/.build/clang-module-cache}"
    export SWIFTPM_MODULECACHE_OVERRIDE="${SWIFTPM_MODULECACHE_OVERRIDE:-$ROOT/.build/swiftpm-module-cache}"
    env -u SC_MAC_GUI_COMPOSITION bash "$ROOT/mac/test-core-active.sh" --disable-sandbox \
        --scratch-path "$ROOT/.build/mac-private-receiver-transport" \
        --filter MacReceiverTransportRuntimeTests
    printf 'ok: Rust-required fake socket/timer tests preserve typed pending/auth/owner/release semantics\n'

fi
