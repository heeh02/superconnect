#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd "$(dirname "$0")/../.." && pwd)"
transport_target_dir="${CARGO_TARGET_DIR:-$repo_root/target/transport}"
export CARGO_TARGET_DIR="$transport_target_dir"
export CARGO_BUILD_JOBS="${CARGO_BUILD_JOBS:-2}"

cargo build --offline --manifest-path "$repo_root/transport/Cargo.toml"

cc -std=c11 -Wall -Wextra -Werror \
  -I"$repo_root/transport/include" "$repo_root/transport/tests/abi_smoke.c" \
  -L"$transport_target_dir/debug" -lsuperconnect_transport \
  -Wl,-rpath,"$transport_target_dir/debug" -o "$transport_target_dir/transport-abi-c"
"$transport_target_dir/transport-abi-c"

# The C++ smoke drives a real exported-ABI loopback accept/connect and writer roundtrip.
c++ -std=c++17 -Wall -Wextra -Werror -pthread \
  -I"$repo_root/transport/include" "$repo_root/transport/tests/abi_smoke.cpp" \
  -L"$transport_target_dir/debug" -lsuperconnect_transport \
  -Wl,-rpath,"$transport_target_dir/debug" -o "$transport_target_dir/transport-abi-cpp"
"$transport_target_dir/transport-abi-cpp"
