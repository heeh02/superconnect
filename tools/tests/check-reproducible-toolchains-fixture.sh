#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"

python3 "$ROOT/tools/check-toolchain-lock.py"

rustc_version="$($ROOT/tools/with-rust-toolchain.sh rustc --version)"
[[ "$rustc_version" == rustc\ 1.97.1\ * ]] || {
  printf 'reproducible_toolchains: unexpected rustc: %s\n' "$rustc_version" >&2
  exit 1
}

# cargo-fmt and cargo-clippy are sibling binaries in the selected toolchain. This
# catches wrappers that select rustc but forget to prepend that toolchain's bin
# directory before cargo resolves subcommands.
fmt_version="$($ROOT/tools/with-rust-toolchain.sh cargo fmt --version)"
clippy_version="$($ROOT/tools/with-rust-toolchain.sh cargo clippy --version)"
[[ "$fmt_version" == rustfmt\ 1.9.0-stable\ * ]] || {
  printf 'reproducible_toolchains: unexpected rustfmt: %s\n' "$fmt_version" >&2
  exit 1
}
[[ "$clippy_version" == clippy\ 0.1.97\ * ]] || {
  printf 'reproducible_toolchains: unexpected clippy: %s\n' "$clippy_version" >&2
  exit 1
}

rustc_path="$(rustup which --toolchain 1.97.1 rustc)"
rust_sysroot="$($rustc_path --print sysroot)"
rust_host="$($rustc_path -vV | sed -n 's/^host: //p')"
rust_llvm_nm="$rust_sysroot/lib/rustlib/$rust_host/bin/llvm-nm"
[[ -x "$rust_llvm_nm" ]] || {
  printf 'reproducible_toolchains: pinned llvm-nm missing: %s\n' "$rust_llvm_nm" >&2
  exit 1
}
"$rust_llvm_nm" --version | grep -Fq 'LLVM version 22.1.6-rust-1.97.1-stable' || {
  printf 'reproducible_toolchains: pinned llvm-nm version mismatch\n' >&2
  exit 1
}

printf 'PASS: pinned Rust subcommands and matching llvm-nm are discoverable\n'
