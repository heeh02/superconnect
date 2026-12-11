#!/bin/zsh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
source "$ROOT/tools/lib/rust-toolchain.sh"
sc_load_rust_toolchain "$ROOT"
HEADER_TEST="$ROOT/core/tests/header_compile.c"
ABI_PROBE="$ROOT/core/tests/core_abi_runtime_probe.c"
BEHAVIOR_PROBE="$ROOT/tools/target_core_abi_probe.c"
BEHAVIOR_VERIFIER="$ROOT/tools/core_abi_behavior_evidence.py"
LEGACY_A_SIGNATURE_FIXTURE="$ROOT/core/tests/legacy_a_input_signature_negative.c"
LEGACY_A_ARCHIVE_FIXTURE="$ROOT/core/tests/legacy_a_input_archive_fixture.c"
ABI_MANIFEST_TOOL="$ROOT/tools/core_abi_manifest.py"
INCLUDE_DIR="$ROOT/core/include"
BASELINE="$ROOT/qa/baselines/product-symbols/core-abi.txt"
BUILD_DIR="$(mktemp -d "${TMPDIR:-/tmp}/superconnect-core-abi.XXXXXX")"
trap 'rm -rf "$BUILD_DIR"' EXIT

case "$(uname -s):$(uname -m)" in
  Darwin:arm64) abi_target=aarch64-apple-darwin ;;
  Darwin:x86_64) abi_target=x86_64-apple-darwin ;;
  Linux:x86_64|Linux:amd64) abi_target=x86_64-unknown-linux-gnu ;;
  *) print -u2 -- "core_abi: unsupported manifest host target"; exit 1 ;;
esac
PYTHONDONTWRITEBYTECODE=1 python3 "$ABI_MANIFEST_TOOL" symbols \
  --target "$abi_target" --output "$BASELINE" --check
PYTHONDONTWRITEBYTECODE=1 python3 "$ABI_MANIFEST_TOOL" generate-set --check
typeset -A manifest_identities
for variant in full minimal; do
  manifest="$BUILD_DIR/core-abi-manifest-$variant.json"
  PYTHONDONTWRITEBYTECODE=1 python3 "$ABI_MANIFEST_TOOL" generate \
    --target "$abi_target" --variant "$variant" --output "$manifest" >/dev/null
  manifest_identities[$variant]="$(PYTHONDONTWRITEBYTECODE=1 python3 \
    "$ABI_MANIFEST_TOOL" identity --manifest "$manifest")"
done
[[ "${manifest_identities[full]}" != "${manifest_identities[minimal]}" ]] || {
  print -u2 -- "core_abi: full and minimal manifests must have distinct identities"
  exit 1
}

HEADER_FIXTURES=(
  "$HEADER_TEST"
  "$ROOT/core/tests/admission_header_compile.c"
  "$ROOT/core/tests/auth_v1_header_compile.c"
  "$ROOT/core/tests/capability_header_compile.c"
  "$ROOT/core/tests/capability_intent_v2_header_compile.c"
  "$ROOT/core/tests/collaboration_intent_header_compile.c"
  "$ROOT/core/tests/connection_recovery_header_compile.c"
  "$ROOT/core/tests/input_ownership_header_compile.c"
  "$ROOT/core/tests/listener_lifecycle_header_compile.c"
  "$ROOT/core/tests/media_ledger_header_compile.c"
  "$ROOT/core/tests/media_recovery_header_compile.c"
  "$ROOT/core/tests/receiver_progress_header_compile.c"
  "$ROOT/core/tests/receiver_presentation_header_compile.c"
  "$ROOT/core/tests/record_v1_header_compile.c"
  "$ROOT/core/tests/secure_connection_header_compile.c"
  "$ROOT/core/tests/session_header_compile.c"
  "$ROOT/core/tests/source_lifecycle_header_compile.c"
  "$ROOT/core/tests/video_meta_header_compile.c"
  "$ROOT/core/tests/core_umbrella_header_smoke.c"
  "$ROOT/core/tests/canonical_input_abi_header_compile.c"
)

compile_header_fixture() {
  local source="$1"
  local fixture_name="${source##*/}"
  fixture_name="${fixture_name%.c}"

  clang -std=c11 -Wall -Wextra -Werror -I"$INCLUDE_DIR" \
    -c "$source" -o "$BUILD_DIR/$fixture_name-c.o"
  clang++ -x c++ -std=c++17 -Wall -Wextra -Werror -I"$INCLUDE_DIR" \
    -c "$source" -o "$BUILD_DIR/$fixture_name-cxx.o"
  clang -m32 -std=c11 -Wall -Wextra -Werror -I"$INCLUDE_DIR" \
    -fsyntax-only "$source"
  clang++ -m32 -x c++ -std=c++17 -Wall -Wextra -Werror -I"$INCLUDE_DIR" \
    -fsyntax-only "$source"
  clang -target i686-pc-windows-msvc -std=c11 -Wall -Wextra -Werror -I"$INCLUDE_DIR" \
    -fsyntax-only "$source"
  clang++ -target i686-pc-windows-msvc -x c++ -std=c++17 -Wall -Wextra -Werror -I"$INCLUDE_DIR" \
    -fsyntax-only "$source"
}

for fixture in "${HEADER_FIXTURES[@]}"; do
  compile_header_fixture "$fixture"
done

legacy_diagnostics="$BUILD_DIR/legacy-a-input-signature.log"
if clang -std=c11 -Wall -Wextra -Werror -I"$INCLUDE_DIR" \
  -fsyntax-only "$LEGACY_A_SIGNATURE_FIXTURE" 2>"$legacy_diagnostics"; then
  print -u2 -- "core_abi: conflicting A-line input v1 signatures were accepted"
  exit 1
fi
if ! grep -Fq "conflicting types for 'sc_input_encode_v1'" "$legacy_diagnostics" \
  || ! grep -Fq "conflicting types for 'sc_input_decode_v1'" "$legacy_diagnostics"; then
  print -u2 -- "core_abi: legacy signature fixture failed for an unexpected reason"
  cat "$legacy_diagnostics" >&2
  exit 1
fi

legacy_object="$BUILD_DIR/legacy-a-input.o"
legacy_archive="$BUILD_DIR/legacy-a-input.a"
legacy_probe="$BUILD_DIR/legacy-a-input-probe"
clang -std=c11 -Wall -Wextra -Werror \
  -DLEGACY_GRAFTED_ABI_ID_V1="0x${manifest_identities[full]}ULL" \
  -c "$LEGACY_A_ARCHIVE_FIXTURE" -o "$legacy_object"
ar rcs "$legacy_archive" "$legacy_object"
clang -std=c11 -Wall -Wextra -Werror -I"$INCLUDE_DIR" "$ABI_PROBE" \
  "$legacy_archive" -o "$legacy_probe"
if "$legacy_probe"; then
  print -u2 -- "core_abi: runtime probe accepted an A-signature archive with a grafted identity"
  exit 1
else
  legacy_probe_status=$?
fi
if [[ "$legacy_probe_status" != 11 ]]; then
  print -u2 -- \
    "core_abi: legacy archive was rejected for the wrong reason: status=$legacy_probe_status"
  exit 1
fi

[[ "$(getconf LONG_BIT)" == 64 ]] || {
  print -u2 -- "core_abi: shipping ffi-release archives are 64-bit only"
  exit 1
}

if [[ ! -x "$ROOT/tools/with-rust-toolchain.sh" ]]; then
  print -u2 -- "core_abi: pinned Rust toolchain wrapper is not executable"
  exit 1
fi
cargo_cmd=("$ROOT/tools/with-rust-toolchain.sh" cargo)

build_variant() {
  local variant="$1"
  local target_dir="$BUILD_DIR/cargo-$variant"
  local -a build_args
  build_args=(
    build
    --locked
    --manifest-path "$ROOT/core/Cargo.toml"
    --profile ffi-release
    --target-dir "$target_dir"
  )
  case "$variant" in
    full) ;;
    minimal) build_args+=(--no-default-features) ;;
    *) print -u2 -- "core_abi: unknown variant: $variant"; exit 1 ;;
  esac
  "${cargo_cmd[@]}" "${build_args[@]}"
  local archive="$target_dir/ffi-release/libsuperconnect_core.a"
  [[ -f "$archive" ]] || {
    print -u2 -- "core_abi: archive missing: $variant:$archive"
    exit 1
  }
  print -r -- "$archive"
}

probe_variant() {
  local variant="$1"
  local archive="$2"
  local probe="$BUILD_DIR/abi-probe-$variant"
  local raw_symbols="$BUILD_DIR/symbols-$variant-raw.txt"
  local symbols="$BUILD_DIR/symbols-$variant.txt"
  local duplicate_symbols
  local -a variant_defines
  variant_defines=()
  if [[ "$variant" == "minimal" ]]; then
    variant_defines+=(-DSC_CORE_ABI_VARIANT_MINIMAL=1)
  fi

  if [[ "$(uname -s)" == Darwin ]]; then
    # Force-loading makes duplicate C exports a link error and also works around
    # older Apple nm versions that cannot parse current LLVM object attributes.
    clang -std=c11 -Wall -Wextra -Werror "${variant_defines[@]}" \
      -I"$INCLUDE_DIR" "$ABI_PROBE" \
      -Wl,-force_load,"$archive" -o "$probe"
    nm -gU "$probe" | awk '{print $NF}' \
      | sed -n 's/^_\(sc_[A-Za-z0-9_]*\)$/\1/p' > "$raw_symbols"
  else
    # Non-Darwin must link and execute the same runtime probe; nm alone cannot
    # distinguish a same-name function with the old A-line calling convention.
    clang -std=c11 -Wall -Wextra -Werror "${variant_defines[@]}" \
      -I"$INCLUDE_DIR" "$ABI_PROBE" "$archive" \
      -ldl -lpthread -lgcc_s -lc -lm -lrt -lutil -o "$probe"
    nm -g --defined-only "$archive" | awk '{print $NF}' \
      | sed -n 's/^\(sc_[A-Za-z0-9_]*\)$/\1/p' > "$raw_symbols"
  fi
  "$probe"

  duplicate_symbols="$(sort "$raw_symbols" | uniq -d)"
  if [[ -n "$duplicate_symbols" ]]; then
    print -u2 -- "core_abi: duplicate C exports in $variant archive"
    print -u2 -- "$duplicate_symbols"
    exit 1
  fi
  sort "$raw_symbols" > "$symbols"

  local required
  for required in \
    sc_core_abi_version_v1 \
    sc_core_abi_identity_v1 \
    sc_input_encode_v1 \
    sc_input_decode_v1 \
    sc_input_is_replaceable_v1 \
    sc_input_sequenced_encode_v1 \
    sc_input_sequenced_decode_v1; do
    grep -Fxq "$required" "$symbols" || {
      print -u2 -- "core_abi: $variant archive lacks canonical symbol: $required"
      exit 1
    }
  done
  if grep -Fxq 'sc_core_test_panic_v1' "$symbols"; then
    print -u2 -- "core_abi: test-only panic probe leaked into $variant archive"
    exit 1
  fi
  if grep -Fxq 'sc_collaboration_intent_legacy_defaults_v1' "$symbols"; then
    print -u2 -- "core_abi: retired collaboration defaults leaked into $variant archive"
    exit 1
  fi
}

typeset -A variant_archives
for variant in full minimal; do
  archive="$(build_variant "$variant")"
  variant_archives[$variant]="$archive"
  probe_variant "$variant" "$archive"
done

/usr/bin/diff -u "$BASELINE" "$BUILD_DIR/symbols-full.txt"
full_expected_count="$(wc -l < "$BASELINE" | tr -d ' ')"
full_observed_count="$(wc -l < "$BUILD_DIR/symbols-full.txt" | tr -d ' ')"
[[ "$full_observed_count" == "$full_expected_count" ]] || {
  print -u2 -- \
    "core_abi: full symbol count differs from reviewed baseline: expected=$full_expected_count observed=$full_observed_count"
  exit 1
}
grep -Fvx \
  -e sc_connection_recovery_apply_v1 \
  -e sc_connection_recovery_free_v1 \
  -e sc_connection_recovery_new_v1 \
  -e sc_connection_recovery_snapshot_v1 \
  "$BUILD_DIR/symbols-full.txt" > "$BUILD_DIR/symbols-minimal-expected.txt"
/usr/bin/diff -u "$BUILD_DIR/symbols-minimal-expected.txt" "$BUILD_DIR/symbols-minimal.txt"
minimal_expected_count="$(wc -l < "$BUILD_DIR/symbols-minimal-expected.txt" | tr -d ' ')"
minimal_observed_count="$(wc -l < "$BUILD_DIR/symbols-minimal.txt" | tr -d ' ')"
[[ "$minimal_observed_count" == "$minimal_expected_count" ]] || {
  print -u2 -- \
    "core_abi: minimal symbol count differs from derived full-minus-feature surface: expected=$minimal_expected_count observed=$minimal_observed_count"
  exit 1
}

case "$(uname -s)" in
  Darwin) probe_platform=macos ;;
  Linux) probe_platform=linux ;;
  *) print -u2 -- "core_abi: unsupported behavior-probe host"; exit 1 ;;
esac
case "$(uname -m)" in
  arm64|aarch64) probe_architecture=arm64 ;;
  x86_64|amd64) probe_architecture=x86_64 ;;
  *) print -u2 -- "core_abi: unsupported behavior-probe architecture"; exit 1 ;;
esac

behavior_probe="$BUILD_DIR/target-core-abi-probe"
if [[ "$probe_platform" == macos ]]; then
  clang -std=c11 -Wall -Wextra -Werror -pedantic -I"$INCLUDE_DIR" \
    "$BEHAVIOR_PROBE" -o "$behavior_probe"
else
  clang -std=c11 -Wall -Wextra -Werror -pedantic -I"$INCLUDE_DIR" \
    "$BEHAVIOR_PROBE" -ldl -o "$behavior_probe"
fi

probe_dynamic_variant() {
  local variant="$1"
  local archive="$2"
  local library="$BUILD_DIR/libcore-$variant"
  local output="$BUILD_DIR/behavior-$variant.json"
  if [[ "$probe_platform" == macos ]]; then
    library+=".dylib"
    clang -dynamiclib -Wl,-force_load,"$archive" -o "$library"
  else
    library+=".so"
    clang -shared -Wl,--whole-archive "$archive" -Wl,--no-whole-archive \
      -ldl -lpthread -lgcc_s -lc -lm -lrt -lutil -o "$library"
  fi
  "$behavior_probe" "$library" > "$output"
  PYTHONDONTWRITEBYTECODE=1 python3 "$BEHAVIOR_VERIFIER" verify-probe \
    --probe-output "$output" \
    --platform "$probe_platform" \
    --architecture "$probe_architecture" \
    --abi-identity "${manifest_identities[$variant]}"
}

for variant in full minimal; do
  probe_dynamic_variant "$variant" "${variant_archives[$variant]}"
done

legacy_library="$BUILD_DIR/legacy-a-input"
if [[ "$probe_platform" == macos ]]; then
  legacy_library+=".dylib"
  clang -std=c11 -Wall -Wextra -Werror -pedantic -dynamiclib \
    "$LEGACY_A_ARCHIVE_FIXTURE" -o "$legacy_library"
else
  legacy_library+=".so"
  clang -std=c11 -Wall -Wextra -Werror -pedantic -shared -fPIC \
    "$LEGACY_A_ARCHIVE_FIXTURE" -o "$legacy_library"
fi
"$behavior_probe" "$legacy_library" > "$BUILD_DIR/behavior-legacy-a.json"
if PYTHONDONTWRITEBYTECODE=1 python3 "$BEHAVIOR_VERIFIER" verify-probe \
  --probe-output "$BUILD_DIR/behavior-legacy-a.json" \
  --platform "$probe_platform" \
  --architecture "$probe_architecture" 2> "$BUILD_DIR/behavior-legacy-a.log"; then
  print -u2 -- "core_abi: behavior verifier accepted full-symbol legacy A library"
  exit 1
fi
grep -Fq "code=probe-value" "$BUILD_DIR/behavior-legacy-a.log" || {
  print -u2 -- "core_abi: legacy behavior was rejected for an unexpected reason"
  cat "$BUILD_DIR/behavior-legacy-a.log" >&2
  exit 1
}
PYTHONDONTWRITEBYTECODE=1 python3 \
  "$ROOT/tools/tests/test_core_abi_behavior_evidence.py"
PYTHONDONTWRITEBYTECODE=1 python3 \
  "$ROOT/tools/tests/test_core_abi_manifest.py"
PYTHONDONTWRITEBYTECODE=1 python3 \
  "$ROOT/tools/tests/test_core_ffi_build_inputs.py"
PYTHONDONTWRITEBYTECODE=1 python3 \
  "$ROOT/tools/tests/test_core_ffi_receipt.py"

print -- "ok: generated target/variant manifests, identities, exact symbols, and canonical behavior match full/minimal core archives; ABI mutations and full-symbol legacy A behavior rejected; C11/C++17 32/64-bit headers compile"
