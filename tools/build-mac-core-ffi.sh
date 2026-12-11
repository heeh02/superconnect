#!/usr/bin/env bash
# Toolchain authority: release/TOOLCHAINS.lock.json
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PROFILE=ffi-release

usage() {
    printf 'usage: %s <--host|--universal>\n' "$0" >&2
    exit 64
}

[[ $# -eq 1 ]] || usage
case "$1" in
    --host)
        case "$(uname -m)" in
            arm64) target=aarch64-apple-darwin ;;
            x86_64) target=x86_64-apple-darwin ;;
            *) printf 'mac_core_ffi_unsupported_host: %s\n' "$(uname -m)" >&2; exit 65 ;;
        esac
        "$ROOT/tools/build-core-ffi.sh" --target "$target" --profile "$PROFILE" >&2
        output="$ROOT/.build/core-ffi/$target/$PROFILE"
        ;;
    --universal)
        for target in aarch64-apple-darwin x86_64-apple-darwin; do
            "$ROOT/tools/build-core-ffi.sh" --target "$target" --profile "$PROFILE" >&2
        done
        output="$ROOT/.build/core-ffi/apple-universal/$PROFILE"
        mkdir -p "$output"
        "$ROOT/tools/with-apple-toolchain.sh" xcrun lipo -create \
            "$ROOT/.build/core-ffi/aarch64-apple-darwin/$PROFILE/libsuperconnect_core.a" \
            "$ROOT/.build/core-ffi/x86_64-apple-darwin/$PROFILE/libsuperconnect_core.a" \
            -output "$output/libsuperconnect_core.a"
        archs="$("$ROOT/tools/with-apple-toolchain.sh" xcrun lipo -archs "$output/libsuperconnect_core.a")"
        [[ "$archs" == *arm64* && "$archs" == *x86_64* ]] || {
            printf 'mac_core_ffi_universal_arch_mismatch: %s\n' "$archs" >&2
            exit 1
        }
        ;;
    *) usage ;;
esac

[[ -s "$output/libsuperconnect_core.a" ]] || {
    printf 'mac_core_ffi_archive_missing: %s\n' "$output/libsuperconnect_core.a" >&2
    exit 1
}
printf '%s\n' "$output"
