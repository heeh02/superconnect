#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
CHECKER="$ROOT/tools/check-module-size.sh"
TMP_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/sc-module-size.XXXXXX")"
trap 'rm -rf "$TMP_ROOT"' EXIT

make_lines() {
  local path="$1"
  local count="$2"
  mkdir -p "$(dirname "$path")"
  awk -v count="$count" 'BEGIN { for (i = 1; i <= count; i++) print "line " i }' > "$path"
}

expect_failure() {
  local expected="$1"
  shift
  local log="$TMP_ROOT/failure.log"
  if "$@" >"$log" 2>&1; then
    printf 'fixture expected failure: %s\n' "$expected" >&2
    exit 1
  fi
  if ! grep -Fq -- "$expected" "$log"; then
    printf 'fixture missing diagnostic: %s\n' "$expected" >&2
    sed -n '1,120p' "$log" >&2
    exit 1
  fi
}

PROJECT="$TMP_ROOT/project"
BUDGET="$TMP_ROOT/debt.tsv"
make_lines "$PROJECT/core/src/small.rs" 10
printf 'path\tceiling\ttarget\taction\n' > "$BUDGET"

"$CHECKER" --root "$PROJECT" --budget "$BUDGET" --max-lines 10

make_lines "$PROJECT/core/src/new_monolith.rs" 11
expect_failure 'module_size_new_oversized' \
  "$CHECKER" --root "$PROJECT" --budget "$BUDGET" --max-lines 10
rm "$PROJECT/core/src/new_monolith.rs"

for source in transport/src/new.rs transport/include/new.h linux/src/new.rs linux/native/new.cpp; do
  make_lines "$PROJECT/$source" 11
  expect_failure "module_size_new_oversized: path=$source" \
    "$CHECKER" --root "$PROJECT" --budget "$BUDGET" --max-lines 10
  rm "$PROJECT/$source"
done

make_lines "$PROJECT/core/src/legacy.rs" 12
printf 'core/src/legacy.rs\t12\t10\tsplit reducer from effects\n' >> "$BUDGET"
"$CHECKER" --root "$PROJECT" --budget "$BUDGET" --max-lines 10

make_lines "$PROJECT/core/src/legacy.rs" 13
expect_failure 'module_size_debt_grew' \
  "$CHECKER" --root "$PROJECT" --budget "$BUDGET" --max-lines 10

make_lines "$PROJECT/core/src/legacy.rs" 10
expect_failure 'module_size_stale_exemption' \
  "$CHECKER" --root "$PROJECT" --budget "$BUDGET" --max-lines 10

printf 'ok: module size fixture\n'
