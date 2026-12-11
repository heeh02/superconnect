#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
BUILD_ROOT="$ROOT/.build"
mkdir -p "$BUILD_ROOT"
BUILD="$(mktemp -d "$BUILD_ROOT/android-core-abi-observer.XXXXXX")"
trap 'rm -rf "$BUILD"' EXIT

case "$(uname -s):$(uname -m)" in
  Darwin:arm64) target=aarch64-apple-darwin; architecture=arm64; library="$BUILD/libsuperconnect_wire.dylib" ;;
  Darwin:x86_64) target=x86_64-apple-darwin; architecture=x86_64; library="$BUILD/libsuperconnect_wire.dylib" ;;
  Linux:x86_64) target=x86_64-unknown-linux-gnu; architecture=x86_64; library="$BUILD/libsuperconnect_wire.so" ;;
  *) printf 'android_core_abi_host_unsupported\n' >&2; exit 75 ;;
esac

SC_CORE_FFI_OUTPUT_ROOT="$BUILD/core-output" \
SC_CORE_CARGO_TARGET_DIR="$BUILD/cargo-target" \
  "$ROOT/tools/build-core-ffi.sh" --target "$target" --profile ffi-release
archive="$BUILD/core-output/$target/ffi-release/libsuperconnect_core.a"
[[ -s "$archive" ]] || { printf 'android_core_abi_host_archive_missing\n' >&2; exit 1; }

cxx="${CXX:-$(command -v clang++)}"
cc="${CC:-$(command -v clang)}"
common=(
  -D__ANDROID__=1 -std=c++17 -O2 -Wall -Wextra -Werror -fvisibility=hidden
  -I"$ROOT/android/core-wire/include" -I"$ROOT/core/include"
)
source="$ROOT/android/core-wire/src/AndroidCoreAbiObserver.cpp"
if [[ "$(uname -s)" == Darwin ]]; then
  "$cxx" "${common[@]}" -dynamiclib "$source" -Wl,-force_load,"$archive" \
    -framework Security -o "$library"
  "$cxx" "${common[@]}" \
    "$ROOT/android/core-wire/tests/core_abi_observer_fd_test.cpp" "$source" "$archive" \
    -framework Security -o "$BUILD/fd-test"
  "$cc" -std=c11 -O2 -Wall -Wextra -Werror \
    "$ROOT/android/core-wire/tools/CoreAbiObserverRunner.c" -o "$BUILD/runner"
  "$cc" -std=c11 -O2 -Wall -Wextra -Werror \
    -DSC_MOBILE_CORE_ABI_RUN_TIMEOUT_MS=200 \
    "$ROOT/android/core-wire/tools/CoreAbiObserverRunner.c" -o "$BUILD/runner-short"
  "$cc" -std=c11 -Wall -Wextra -Werror -dynamiclib \
    -DSC_FIXTURE_CONSTRUCTOR_HANG=1 \
    "$ROOT/android/core-wire/tests/core_abi_observer_runner_hang_fixture.c" \
    -o "$BUILD/constructor-hang.dylib"
  "$cc" -std=c11 -Wall -Wextra -Werror -dynamiclib \
    -DSC_FIXTURE_PARTIAL_OBSERVER_HANG=1 \
    "$ROOT/android/core-wire/tests/core_abi_observer_runner_hang_fixture.c" \
    -o "$BUILD/partial-hang.dylib"
  "$cc" -std=c11 -Wall -Wextra -Werror -dynamiclib \
    -DSC_FIXTURE_CLOSE_WRITER_HANG=1 \
    "$ROOT/android/core-wire/tests/core_abi_observer_runner_hang_fixture.c" \
    -o "$BUILD/close-writer-hang.dylib"
  nm -gU "$library" | awk '{print $NF}' | sed -n 's/^_\(sc_[A-Za-z0-9_]*\)$/\1/p' \
    > "$BUILD/symbols.txt"
else
  "$cxx" "${common[@]}" -shared -fPIC "$source" \
    -Wl,--whole-archive "$archive" -Wl,--no-whole-archive \
    -ldl -lpthread -lgcc_s -lc -lm -lrt -lutil -o "$library"
  "$cxx" "${common[@]}" \
    "$ROOT/android/core-wire/tests/core_abi_observer_fd_test.cpp" "$source" "$archive" \
    -ldl -lpthread -lgcc_s -lc -lm -lrt -lutil -o "$BUILD/fd-test"
  "$cc" -std=c11 -O2 -Wall -Wextra -Werror \
    "$ROOT/android/core-wire/tools/CoreAbiObserverRunner.c" -ldl -o "$BUILD/runner"
  "$cc" -std=c11 -O2 -Wall -Wextra -Werror \
    -DSC_MOBILE_CORE_ABI_RUN_TIMEOUT_MS=200 \
    "$ROOT/android/core-wire/tools/CoreAbiObserverRunner.c" -ldl -o "$BUILD/runner-short"
  "$cc" -std=c11 -Wall -Wextra -Werror -shared -fPIC \
    -DSC_FIXTURE_CONSTRUCTOR_HANG=1 \
    "$ROOT/android/core-wire/tests/core_abi_observer_runner_hang_fixture.c" \
    -o "$BUILD/constructor-hang.so"
  "$cc" -std=c11 -Wall -Wextra -Werror -shared -fPIC \
    -DSC_FIXTURE_PARTIAL_OBSERVER_HANG=1 \
    "$ROOT/android/core-wire/tests/core_abi_observer_runner_hang_fixture.c" \
    -o "$BUILD/partial-hang.so"
  "$cc" -std=c11 -Wall -Wextra -Werror -shared -fPIC \
    -DSC_FIXTURE_CLOSE_WRITER_HANG=1 \
    "$ROOT/android/core-wire/tests/core_abi_observer_runner_hang_fixture.c" \
    -o "$BUILD/close-writer-hang.so"
  nm -g --defined-only "$library" | awk '{print $NF}' \
    | sed -n 's/^\(sc_[A-Za-z0-9_]*\)$/\1/p' > "$BUILD/symbols.txt"
fi

for symbol in \
  sc_android_core_abi_observe_fd_v1 \
  sc_core_abi_version_v1 sc_core_abi_identity_v1 \
  sc_input_encode_v1 sc_input_decode_v1 \
  sc_input_sequenced_encode_v1 sc_input_sequenced_decode_v1; do
  [[ "$(grep -Fxc "$symbol" "$BUILD/symbols.txt")" -eq 1 ]] || {
    printf 'android_core_abi_host_export_not_exact: %s\n' "$symbol" >&2
    exit 1
  }
done
observer_like="$(grep '^sc_android_core_abi_observe' "$BUILD/symbols.txt" || true)"
[[ "$observer_like" == sc_android_core_abi_observe_fd_v1 ]] || {
  printf 'android_core_abi_host_observer_surface_not_exact\n' >&2; exit 1
}

"$BUILD/fd-test"
nonce='abababababababababababababababababababababababababababababababab'
"$BUILD/runner" "$library" "$nonce" > "$BUILD/run-envelope.json"
PYTHONDONTWRITEBYTECODE=1 python3 - \
  "$ROOT" "$BUILD/run-envelope.json" "$nonce" "$architecture" <<'PY'
import sys
from pathlib import Path
sys.path.insert(0, str(Path(sys.argv[1]) / "tools"))
from mobile_core_abi_product_behavior import parse_run_envelope_bytes
parse_run_envelope_bytes(
    Path(sys.argv[2]).read_bytes(),
    expected_platform="android",
    expected_nonce=sys.argv[3],
    expected_architecture=sys.argv[4],
)
PY

if [[ "$(uname -s)" == Darwin ]]; then
  hang_libraries=(
    "$BUILD/constructor-hang.dylib"
    "$BUILD/partial-hang.dylib"
    "$BUILD/close-writer-hang.dylib"
  )
else
  hang_libraries=(
    "$BUILD/constructor-hang.so"
    "$BUILD/partial-hang.so"
    "$BUILD/close-writer-hang.so"
  )
fi
for hang_library in "${hang_libraries[@]}"; do
  set +e
  "$BUILD/runner-short" "$hang_library" "$nonce" > "$BUILD/hang-output"
  hang_status=$?
  set -e
  [[ "$hang_status" -eq 68 && ! -s "$BUILD/hang-output" ]] || {
    printf 'android_core_abi_runner_hang_not_bounded: %s status=%s\n' \
      "$hang_library" "$hang_status" >&2
    exit 1
  }
done

for poison in LD_SC_FIXTURE DYLD_SC_FIXTURE LIBPATH; do
  set +e
  env "$poison=$BUILD" "$BUILD/runner" "$library" "$nonce" \
    > "$BUILD/poison-output"
  poison_status=$?
  set -e
  [[ "$poison_status" -eq 64 && ! -s "$BUILD/poison-output" ]] || {
    printf 'android_core_abi_runner_loader_environment_not_rejected: %s status=%s\n' \
      "$poison" "$poison_status" >&2
    exit 1
  }
done

printf 'not-a-dynamic-library\n' > "$BUILD/non-library"
set +e
"$BUILD/runner" "$BUILD/non-library" "$nonce" > "$BUILD/unavailable-output"
unavailable_status=$?
set -e
[[ "$unavailable_status" -eq 75 && ! -s "$BUILD/unavailable-output" ]] || {
  printf 'android_core_abi_runner_dlopen_unavailable_not_exit75: status=%s\n' \
    "$unavailable_status" >&2
  exit 1
}

printf 'ok: Android Core ABI fd observer and nonce-bound host runner\n'
