#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
MODE="${1:-full}"
if [[ "$MODE" != "full" && "$MODE" != "--structure-only" ]]; then
    printf 'usage: %s [--structure-only]\n' "$0" >&2
    exit 64
fi

CORE="$ROOT/mac/Sources/SuperconnectCore"
PRIVATE="$ROOT/mac/Sources/SuperconnectPrivateReverseSink"
sources=(
    "$CORE/PortableCapabilityTypes.swift"
    "$CORE/PortableCapabilityWireCodec.swift"
    "$CORE/PortableCapabilityCodec.swift"
    "$CORE/PortableCapabilityRuntime.swift"
    "$CORE/RustCapabilityNegotiationDriver.swift"
    "$PRIVATE/MacPrivateResponderCapabilityDriver.swift"
)
for source in "${sources[@]}"; do
    test -f "$source" || {
        printf 'mac_portable_capability_source_missing: %s\n' "$source" >&2
        exit 1
    }
    lines="$(wc -l < "$source" | tr -d '[:space:]')"
    if (( lines > 500 )); then
        printf 'mac_portable_capability_source_oversized: %s:%s\n' "$source" "$lines" >&2
        exit 1
    fi
done

types="$CORE/PortableCapabilityTypes.swift"
runtime="$CORE/PortableCapabilityRuntime.swift"
driver="$PRIVATE/MacPrivateResponderCapabilityDriver.swift"
coordinator="$PRIVATE/MacPrivateResponderSessionCoordinator.swift"
wire="$PRIVATE/MacPrivateSessionControlWireCodec.swift"
adapter="$PRIVATE/MacPrivateResponderOwnerTransportAdapter.swift"
connection="$PRIVATE/MacPrivateReceiverConnectionRuntime.swift"
for declaration in \
    PortableCapabilityGeneration PortableCapabilitySide PortableCapabilityRole \
    PortableCapabilityProjection PortableCapabilityAuthorization \
    PortableCapabilityMessage PortableCapabilityEffect PortableCapabilityBinding
do
    grep -Fq "public " "$types" || exit 1
    grep -Fq "$declaration" "$types" || {
        printf 'mac_portable_capability_typed_contract_missing: %s\n' "$declaration" >&2
        exit 1
    }
done
grep -Fq 'message.generation' "$runtime" || {
    printf 'mac_selector_offer_generation_adoption_missing\n' >&2
    exit 1
}
grep -Fq 'configuration.projection != .extend' "$runtime" || {
    printf 'mac_capability_legacy_projection_fail_closed_missing\n' >&2
    exit 1
}
grep -Fq 'side: .offerer' "$CORE/RustCapabilityNegotiationDriver.swift" || {
    printf 'mac_active_offerer_not_migrated_to_portable_binding\n' >&2
    exit 1
}
for proof in 'PortableCapabilityWireCodec.decode(payload)' 'PortableCapabilityWireCodec.encodeData(message)'; do
    grep -Fq "$proof" "$CORE/RustCapabilityNegotiationDriver.swift" || {
        printf 'mac_active_offerer_capability_wire_schema_not_shared: %s\n' "$proof" >&2
        exit 1
    }
done
for proof in 'case "capability": throw' 'PortableCapabilityWireCodec.decode(payload)' \
    'PortableCapabilityWireCodec.encodeData(message)'; do
    grep -Fq "$proof" "$wire" || {
        printf 'mac_responder_strict_capability_wire_missing: %s\n' "$proof" >&2
        exit 1
    }
done

if rg -n 'import (AppKit|SwiftUI|Network|AVFoundation|VideoToolbox)|NW(Connection|Listener)|NSWindow|ReceiverConnection|URLSession' \
    "$CORE/PortableCapabilityTypes.swift" "$CORE/PortableCapabilityCodec.swift" \
    "$CORE/PortableCapabilityWireCodec.swift" \
    "$CORE/PortableCapabilityRuntime.swift" "$driver"; then
    printf 'mac_portable_capability_platform_or_io_leak\n' >&2
    exit 1
fi
if rg -n 'MacPrivateResponderCapabilityDriver' "$ROOT/mac/Sources/superconnect-app"; then
    printf 'mac_private_responder_capability_premature_gui_integration\n' >&2
    exit 1
fi
grep -Fq 'MacPrivateResponderCapabilityNegotiating' "$driver" || {
    printf 'mac_private_responder_capability_negotiating_contract_missing\n' >&2
    exit 1
}
for proof in 'capability.observePeerHello' 'capability.receive' 'postReadyControl'; do
    grep -Fq "$proof" "$coordinator" || {
        printf 'mac_responder_capability_coordinator_route_missing: %s\n' "$proof" >&2
        exit 1
    }
done
grep -Fq 'send(.capability(message)' "$adapter" || {
    printf 'mac_responder_capability_bypasses_owner_transport\n' >&2
    exit 1
}
grep -Fq 'let capability = try dependencies.makeCapability(context)' "$connection" || {
    printf 'mac_responder_connection_capability_not_single_owner\n' >&2
    exit 1
}
grep -Fq '((PortableCapabilityMessage) -> Void)?' "$driver" || {
    printf 'mac_private_responder_typed_message_effect_missing\n' >&2
    exit 1
}
grep -Fq 'sc_mac_private_responder_capability_driver_marker' \
    "$PRIVATE/CompositionMarker.swift" || {
    printf 'mac_private_responder_capability_marker_missing\n' >&2
    exit 1
}
for proof in MacPrivateResponderCapabilityDriver \
    _sc_mac_private_responder_capability_driver_marker
do
    grep -Fq "$proof" "$ROOT/tools/check-mac-private-product-boundary.sh" || {
        printf 'mac_private_responder_capability_product_gate_missing: %s\n' "$proof" >&2
        exit 1
    }
done
grep -Fq 'check-mac-private-product-boundary.sh' \
    "$ROOT/tools/check-mac-product-compositions.sh" || {
    printf 'mac_private_product_boundary_not_reached_from_composition_gate\n' >&2
    exit 1
}

printf 'ok: Mac capability uses one shared schema and one owner-scoped offerer/responder negotiation\n'

if [[ "$MODE" == "full" ]]; then
    export SC_MAC_CORE_FFI_LIBRARY_PATH="$("$ROOT/tools/build-mac-core-ffi.sh" --host)"
    export CLANG_MODULE_CACHE_PATH="${CLANG_MODULE_CACHE_PATH:-/tmp/sc-clang-module-cache}"
    export SWIFTPM_MODULECACHE_OVERRIDE="${SWIFTPM_MODULECACHE_OVERRIDE:-/tmp/sc-swiftpm-module-cache}"
    "$ROOT/tools/with-apple-toolchain.sh" xcrun swift test \
        --disable-sandbox \
        --package-path "$ROOT/mac" \
        --scratch-path "$ROOT/.build/mac-portable-capability-binding-gate" \
        --filter 'PortableCapabilityRuntimeTests|RustCapabilityNegotiationDriverTests|MacPrivateResponderCapabilityDriverTests|MacPrivateResponderCapabilityWireIntegrationTests|MacPrivateSessionControlWireTests'
    printf 'ok: Mac capability reducer, strict wire, owner transport, and Ready traces pass\n'
fi
