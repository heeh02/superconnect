#!/bin/zsh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BASELINES="$ROOT/qa/baselines/test-inventory"
UPDATE=0

if (( $# == 1 )) && [[ "$1" == "--update" ]]; then
  UPDATE=1
elif (( $# != 0 )); then
  print -u2 -- "usage: check-test-inventory.sh [--update]"
  exit 64
fi

TMPDIR_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/sc-test-inventory.XXXXXX")"
trap '/bin/rm -rf "$TMPDIR_ROOT"' EXIT

swift_raw="$TMPDIR_ROOT/mac-swift.raw"
rust_all_raw="$TMPDIR_ROOT/rust-core-all-features.raw"
rust_minimal_raw="$TMPDIR_ROOT/rust-core-minimal.raw"
commercial_verifier_raw="$TMPDIR_ROOT/commercial-verifier.raw"
license_service_raw="$TMPDIR_ROOT/license-service.raw"
windows_configure_log="$TMPDIR_ROOT/windows-ctest-configure.log"
windows_ctest_raw="$TMPDIR_ROOT/windows-ctest.raw.json"
swift_inventory="$TMPDIR_ROOT/mac-swift.txt"
rust_inventory="$TMPDIR_ROOT/rust-core.txt"
commercial_rust_inventory="$TMPDIR_ROOT/commercial-rust.txt"
windows_ctest_inventory="$TMPDIR_ROOT/windows-ctest.txt"

for command in python3 cmake ctest git; do
  if ! command -v "$command" >/dev/null 2>&1; then
    print -u2 -- "test_inventory_missing_command: $command"
    exit 73
  fi
done
[[ -x /usr/bin/rsync ]] || {
  print -u2 -- "test_inventory_missing_command: /usr/bin/rsync"
  exit 73
}

# The failure-injection suite is intentionally executed by the inventory gate itself. Its own
# execution edge is frozen below, so retaining the test file while removing this invocation is red.
python3 "$ROOT/tools/tests/test_inventory_execution.py" -q
python3 "$ROOT/tools/tests/test_test_inventory.py" -q
python3 "$ROOT/tools/test_inventory.py" generate \
  --root "$ROOT" \
  --output "$TMPDIR_ROOT"

# ffi-release deliberately rejects a dirty source tree. Inventory generation still has to enumerate
# the exact current candidate tree before it is committed, so create a throwaway Git repository from
# the current canonical Core input selection, commit that snapshot, and build only the host archive
# used by `swift test list`. This synthetic commit is never release evidence.
clean_core_repo="$TMPDIR_ROOT/clean-core-repository"
clean_core_paths="$TMPDIR_ROOT/clean-core-paths.txt"
clean_core_output="$TMPDIR_ROOT/clean-core-output"
clean_core_cargo="$TMPDIR_ROOT/clean-core-cargo"
mkdir -p "$clean_core_repo"
# Keep the synthetic inventory build on the exact same canonical input selection as the formal
# builder. A copied shell list silently drifted when the ABI/receipt tools were split into modules.
core_selection=("${(@f)$(python3 "$ROOT/tools/core_ffi_build_inputs.py" selection)}")
(( ${#core_selection} > 0 )) || {
  print -u2 -- "test_inventory_clean_core_selection_empty"
  exit 74
}
{
  git -C "$ROOT" ls-files -- "${core_selection[@]}"
  git -C "$ROOT" ls-files --others --exclude-standard -- "${core_selection[@]}"
} | LC_ALL=C sort -u | while IFS= read -r relative_path; do
  [[ -f "$ROOT/$relative_path" ]] && print -r -- "$relative_path"
done > "$clean_core_paths"
[[ -s "$clean_core_paths" ]] || {
  print -u2 -- "test_inventory_clean_core_snapshot_empty"
  exit 74
}
/usr/bin/rsync -a --files-from="$clean_core_paths" "$ROOT/" "$clean_core_repo/"
git -C "$clean_core_repo" init -q
git -C "$clean_core_repo" config user.name "Superconnect Test Inventory"
git -C "$clean_core_repo" config user.email "test-inventory@example.invalid"
git -C "$clean_core_repo" add -A
git -C "$clean_core_repo" commit -q -m "ephemeral current Core inventory snapshot"
case "$(uname -m)" in
  arm64) clean_core_target=aarch64-apple-darwin ;;
  x86_64) clean_core_target=x86_64-apple-darwin ;;
  *) print -u2 -- "test_inventory_swift_host_arch_unsupported"; exit 74 ;;
esac
SC_CORE_FFI_OUTPUT_ROOT="$clean_core_output" \
SC_CORE_CARGO_TARGET_DIR="$clean_core_cargo" \
  bash "$clean_core_repo/tools/build-core-ffi.sh" \
    --target "$clean_core_target" --profile ffi-release --variant full >&2
clean_core_library="$clean_core_output/$clean_core_target/ffi-release"
[[ -s "$clean_core_library/libsuperconnect_core.a" ]] || {
  print -u2 -- "test_inventory_clean_core_archive_missing"
  exit 74
}

CLANG_MODULE_CACHE_PATH="$TMPDIR_ROOT/clang-module-cache" \
SWIFTPM_MODULECACHE_OVERRIDE="$TMPDIR_ROOT/swift-module-cache" \
SC_MAC_CORE_FFI_LIBRARY_PATH="$clean_core_library" \
  "$ROOT/tools/with-apple-toolchain.sh" xcrun swift test \
    --package-path "$ROOT/mac" --disable-sandbox list > "$swift_raw"
awk '/^[[:alnum:]_.-]+\/[[:alnum:]_.-]+(\(\))?$/ { print }' "$swift_raw" \
  | LC_ALL=C sort > "$swift_inventory"
if [[ ! -s "$swift_inventory" ]]; then
  print -u2 -- "test_inventory_empty_swift: swift test list reported no test names"
  exit 70
fi

if [[ ! -x "$ROOT/tools/with-rust-toolchain.sh" ]]; then
  print -u2 -- "test_inventory_missing_pinned_rust_wrapper"
  exit 73
fi
"$ROOT/tools/with-rust-toolchain.sh" cargo test --locked \
  --manifest-path "$ROOT/core/Cargo.toml" --all-features -- --list \
  > "$rust_all_raw" 2>&1
"$ROOT/tools/with-rust-toolchain.sh" cargo test --locked \
  --manifest-path "$ROOT/core/Cargo.toml" --no-default-features -- --list \
  > "$rust_minimal_raw" 2>&1
python3 - "$rust_all_raw" "$rust_minimal_raw" > "$rust_inventory" <<'PY'
from pathlib import Path
import re
import sys

running = re.compile(r"^\s*Running (?:unittests )?(.+?) \(")
doc_tests = re.compile(r"^\s*Doc-tests (.+)$")
test = re.compile(r"^(.+): test$")
entries = []
for mode, source_name in (
    ("all-features", sys.argv[1]),
    ("no-default-features", sys.argv[2]),
):
    source = Path(source_name)
    target = None
    count = 0
    for raw in source.read_text(encoding="utf-8").splitlines():
        target_match = running.match(raw)
        if target_match:
            target = target_match.group(1)
            continue
        doc_match = doc_tests.match(raw)
        if doc_match:
            target = f"doc-tests/{doc_match.group(1)}"
            continue
        test_match = test.match(raw)
        if test_match:
            if target is None:
                raise SystemExit(f"test_inventory_rust_target_missing:{mode}:{test_match.group(1)}")
            entries.append(f"{mode}|{target}|{test_match.group(1)}")
            count += 1
    if count == 0:
        raise SystemExit(f"test_inventory_empty_rust_mode:{mode}")

# Do not de-duplicate. If two generated test binaries expose the same target/name pair, deleting
# either binary must still reduce the line count and fail the baseline comparison.
print("\n".join(sorted(entries)))
PY
if [[ ! -s "$rust_inventory" ]]; then
  print -u2 -- "test_inventory_empty_rust: pinned cargo test -- --list reported no test names"
  exit 71
fi

"$ROOT/tools/with-rust-toolchain.sh" cargo test --locked \
  --manifest-path "$ROOT/commercial/rust/Cargo.toml" -- --list \
  > "$commercial_verifier_raw" 2>&1
"$ROOT/tools/with-rust-toolchain.sh" cargo test --locked \
  --manifest-path "$ROOT/services/licensing/Cargo.toml" -- --list \
  > "$license_service_raw" 2>&1
python3 - "$commercial_verifier_raw" "$license_service_raw" > "$commercial_rust_inventory" <<'PY'
from pathlib import Path
import re
import sys

running = re.compile(r"^\s*Running (?:unittests )?(.+?) \(")
doc_tests = re.compile(r"^\s*Doc-tests (.+)$")
test = re.compile(r"^(.+): test$")
entries = []
for component, source_name in (
    ("commercial-verifier", sys.argv[1]),
    ("license-service", sys.argv[2]),
):
    target = None
    count = 0
    for raw in Path(source_name).read_text(encoding="utf-8").splitlines():
        target_match = running.match(raw)
        if target_match:
            target = target_match.group(1)
            continue
        doc_match = doc_tests.match(raw)
        if doc_match:
            target = f"doc-tests/{doc_match.group(1)}"
            continue
        test_match = test.match(raw)
        if test_match:
            if target is None:
                raise SystemExit(
                    f"test_inventory_commercial_rust_target_missing:{component}:"
                    f"{test_match.group(1)}"
                )
            entries.append(f"{component}|{target}|{test_match.group(1)}")
            count += 1
    if count == 0:
        raise SystemExit(f"test_inventory_empty_commercial_rust:{component}")
print("\n".join(sorted(entries)))
PY
if [[ ! -s "$commercial_rust_inventory" ]]; then
  print -u2 -- "test_inventory_empty_commercial_rust"
  exit 71
fi

windows_build="$TMPDIR_ROOT/windows-ctest-build"
if ! cmake -S "$ROOT/windows" -B "$windows_build" \
    -DSUPERCONNECT_BUILD_WINDOWS_PRODUCT=OFF \
    > "$windows_configure_log" 2>&1; then
  print -u2 -- "test_inventory_windows_cmake_configure_failed"
  tail -n 120 "$windows_configure_log" >&2
  exit 74
fi
ctest --test-dir "$windows_build" --show-only=json-v1 > "$windows_ctest_raw"
python3 - "$windows_ctest_raw" "$ROOT" "$windows_build" > "$windows_ctest_inventory" <<'PY'
import json
import os
import re
import sys
from pathlib import Path

document = json.loads(Path(sys.argv[1]).read_text(encoding="utf-8"))

def aliases(value):
    raw = os.path.normpath(value)
    result = {raw, os.path.realpath(raw)}
    for candidate in tuple(result):
        if candidate.startswith("/private/var/"):
            result.add(candidate.removeprefix("/private"))
        elif candidate.startswith("/var/"):
            result.add(f"/private{candidate}")
    return sorted(result, key=len, reverse=True)

root_aliases = aliases(sys.argv[2])
build_aliases = aliases(sys.argv[3])
tests = document.get("tests")
if not isinstance(tests, list) or not tests:
    raise SystemExit("test_inventory_windows_ctest_empty")

def normalize(value):
    for root in root_aliases:
        value = value.replace(f"{root}/windows/../", f"{root}/")
    for build in build_aliases:
        value = value.replace(build, "$BUILD")
    for root in root_aliases:
        value = value.replace(root, "$ROOT")
    value = re.sub(
        r"(?:[A-Za-z]:)?/[^ =]*/\.rustup/toolchains/[^/ ]+/bin/(cargo|rustc|rustdoc)",
        r"$RUST_TOOLCHAIN/bin/\1",
        value,
    )
    value = re.sub(
        r"(?<==)(?:[A-Za-z]:)?/[^ =]*/bin/(cmake|ctest|node|python3?|ruby|zsh|bash)$",
        r"$HOST_COMMAND/\1",
        value,
    )
    return value

entries = []
seen = set()
for test in tests:
    name = test.get("name")
    if not isinstance(name, str) or not name or name in seen:
        raise SystemExit(f"test_inventory_windows_ctest_name_invalid:{name}")
    seen.add(name)
    command = test.get("command")
    if command is None:
        normalized_command = ["$UNRESOLVED_GENERATED_TARGET"]
    elif not isinstance(command, list) or not all(isinstance(item, str) for item in command):
        raise SystemExit(f"test_inventory_windows_ctest_command_invalid:{name}")
    else:
        normalized_command = [normalize(item) for item in command]
        if normalized_command and os.path.isabs(normalized_command[0]):
            normalized_command[0] = f"$HOST_COMMAND/{Path(normalized_command[0]).name}"
    entries.append(
        f"{name}|command="
        + json.dumps(normalized_command, ensure_ascii=True, separators=(",", ":"))
    )
print("\n".join(sorted(entries)))
PY

inventory_names=(
  mac-swift
  rust-core
  commercial-rust
  protocol-cases
  commercial-tests
  android-tests
  harmony-tests
  windows-tests
  linux-tests
  transport-tests
  ipados-tests
  general-tests
  execution-edges
  candidate-execution
  windows-ctest
)

for name in "${inventory_names[@]}"; do
  generated="$TMPDIR_ROOT/$name.txt"
  if [[ ! -s "$generated" ]]; then
    print -u2 -- "test_inventory_empty_generated: $name"
    exit 72
  fi
  print -- "test_inventory_count $name $(wc -l < "$generated" | tr -d ' ')"
done

if (( UPDATE )); then
  mkdir -p "$BASELINES"
  for name in "${inventory_names[@]}"; do
    baseline="$BASELINES/$name.txt"
    generated="$TMPDIR_ROOT/$name.txt"
    if [[ -f "$baseline" ]]; then
      /usr/bin/diff -u "$baseline" "$generated" || true
    else
      print -- "test_inventory_new_baseline: $baseline"
    fi
  done
  for name in "${inventory_names[@]}"; do
    cp "$TMPDIR_ROOT/$name.txt" "$BASELINES/$name.txt"
  done
  print -- "updated test inventory baselines after displayed semantic diff"
  exit 0
fi

result=0
for name in "${inventory_names[@]}"; do
  baseline="$BASELINES/$name.txt"
  generated="$TMPDIR_ROOT/$name.txt"
  if [[ ! -f "$baseline" ]]; then
    print -u2 -- "test_inventory_missing_baseline: $baseline"
    result=1
  elif ! /usr/bin/diff -u "$baseline" "$generated"; then
    result=1
  fi
done

if (( result )); then
  print -u2 -- "test_inventory_mismatch: run zsh tools/check-test-inventory.sh --update only after reviewing the counts and semantic diff"
  exit 1
fi

print -- "test inventory cases, sources, registrations, and execution edges match baselines"
