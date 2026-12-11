#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
STORE="$ROOT/mac/Sources/superconnect-app/Services/DeviceStore.swift"
BLE="$ROOT/mac/Sources/superconnect-app/Services/Discovery/Wireless/BleDiscovery.swift"
VM="$ROOT/mac/Sources/superconnect-app/ViewModels/AppViewModel.swift"
DASHBOARD="$ROOT/mac/Sources/superconnect-app/Views/DashboardView.swift"

fail() {
    printf 'mac_bluetooth_opt_in_invalid: %s\n' "$1" >&2
    exit 1
}

grep -Fq 'if !(source is BluetoothDeviceDiscovery) { source.start() }' "$STORE" \
    || fail 'DeviceStore startup does not exclude Bluetooth'
grep -Fq 'func enableBluetoothDiscovery()' "$STORE" \
    || fail 'DeviceStore has no explicit Bluetooth action'
grep -Fq 'func start() {}' "$BLE" \
    || fail 'BleDiscovery startup is not inert'
grep -Fq 'guard !self.bluetoothEnabled else { return }' "$BLE" \
    || fail 'BleDiscovery activation is not idempotent'

central_count="$(grep -Fc 'CBCentralManager(' "$BLE")"
[[ "$central_count" = 1 ]] || fail "expected one central construction, found $central_count"
enable_line="$(grep -nF 'func enableBluetoothDiscovery()' "$BLE" | head -1 | cut -d: -f1)"
central_line="$(grep -nF 'CBCentralManager(' "$BLE" | head -1 | cut -d: -f1)"
(( central_line > enable_line )) || fail 'central construction escaped explicit enable action'

grep -Fq 'store.enableBluetoothDiscovery()' "$VM" \
    || fail 'AppViewModel does not forward explicit action'
grep -Fq '开启蓝牙发现（可选）' "$DASHBOARD" \
    || fail 'Dashboard opt-in button is missing'
grep -Fq '.disabled(vm.bluetoothDiscoveryEnabled)' "$DASHBOARD" \
    || fail 'Dashboard opt-in button is not one-shot'
grep -Fq '点击后 macOS 可能请求蓝牙权限' "$DASHBOARD" \
    || fail 'Dashboard does not explain the authorization consequence'

for file in "$STORE" "$BLE" "$VM" "$DASHBOARD"; do
    lines="$(wc -l < "$file" | tr -d '[:space:]')"
    (( lines <= 500 )) || fail "${file#$ROOT/} exceeds 500 lines ($lines)"
done

printf 'ok: Mac Bluetooth discovery is explicit, optional, and one-shot\n'
