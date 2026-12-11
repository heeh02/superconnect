#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="$ROOT/mac/Sources/superconnect-app"
CONNECTION="$APP/Services/Connection"
ENGINE="$CONNECTION/ConnectionEngine.swift"
COORDINATOR="$CONNECTION/ConnectionCoordinator.swift"
OBSOLETE="$CONNECTION/Role/ReceiverConnection.swift"
PRIVATE_SERVICE="$ROOT/mac/Sources/SuperconnectPrivateReverseSink/MacPrivateReceiverService.swift"

if [[ -e "$OBSOLETE" ]]; then
    printf 'mac_obsolete_receiver_connection_stub_present: %s\n' "$OBSOLETE" >&2
    exit 1
fi

if rg -n '\breceiverNotSupported\b' "$APP" -g '*.swift'; then
    printf 'mac_obsolete_receiver_not_supported_error_present\n' >&2
    exit 1
fi

if rg -n '\bReceiverConnection\b|\b(STUB|FUTURE)\b' "$ENGINE" "$COORDINATOR"; then
    printf 'mac_outbound_engine_stale_receiver_stub_contract_present\n' >&2
    exit 1
fi

engine_conformers="$(
    rg -l \
        '^[[:space:]]*((public|internal|package|private|fileprivate|open|final|nonisolated)[[:space:]]+)*(class|struct|actor)[[:space:]]+[A-Za-z_][A-Za-z0-9_]*[^{]*:[^{]*ConnectionEngine([[:space:],{]|$)' \
        "$APP" -g '*.swift' || true
)"
expected_conformer="$CONNECTION/Role/HostConnection.swift"
if [[ "$engine_conformers" != "$expected_conformer" ]]; then
    printf 'mac_outbound_engine_conformers_mismatch: expected=%s actual=%s\n' \
        "$expected_conformer" "${engine_conformers:-<none>}" >&2
    exit 1
fi

environment="$APP/App/AppEnvironment.swift"
for required in \
    'engineFor: { _ in' \
    'HostConnection(pairingRuntime: pairingRuntime, displayGraph: displayGraph)' \
    'primaryDisplayDriver: OptionalPrimaryDisplayDriver(owner: primaryDisplayOwner)' \
    'displayGraph: displayGraph'
do
    grep -Fq "$required" "$environment" || {
        printf 'mac_outbound_product_factory_not_host_only\n' >&2
        exit 1
    }
done
engine_factory="$({
    sed -n '/engineFor: { _ in/,/^[[:space:]]*},$/p' "$environment"
} || true)"
[[ "$(grep -c 'HostConnection(' <<< "$engine_factory")" -eq 2 ]] || {
    printf 'mac_outbound_product_factory_not_host_only\n' >&2
    exit 1
}
if grep -Eq 'Receiver(Connection|Engine)\(' <<< "$engine_factory"; then
    printf 'mac_outbound_product_factory_not_host_only\n' >&2
    exit 1
fi

grep -Fq 'public final class MacPrivateReceiverService' "$PRIVATE_SERVICE" || {
    printf 'mac_private_global_receiver_service_missing\n' >&2
    exit 1
}
if rg -n 'MacPrivateReceiverService[^\n{]*:[^\n{]*ConnectionEngine' "$PRIVATE_SERVICE"; then
    printf 'mac_private_receiver_service_reentered_outbound_engine_registry\n' >&2
    exit 1
fi

printf 'ok: Mac outbound registry remains HostConnection-only; private receiver remains global service\n'
