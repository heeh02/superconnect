#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
export SC_MAC_CORE_FFI_LIBRARY_PATH="$("$ROOT/tools/build-mac-core-ffi.sh" --host)"

"$ROOT/tools/with-apple-toolchain.sh" xcrun swift test \
    --disable-sandbox \
    --package-path "$ROOT/mac" \
    --filter 'MacConnectionRecoveryDriverTests|DeviceStoreTests|ConnectionCoordinatorTests'

grep -Fq 'engine.startRecovering(with: recoverySource)' \
    "$ROOT/mac/Sources/superconnect-app/Services/Connection/ConnectionCoordinator.swift"
if grep -Fq '(await refresher?(device)) ??' \
    "$ROOT/mac/Sources/superconnect-app/Services/Connection/ConnectionCoordinator.swift"; then
    printf 'mac_wireless_snapshot_fallback_present\n' >&2
    exit 1
fi

printf 'ok: Mac active Rust connection recovery and fresh-discovery invariant\n'
