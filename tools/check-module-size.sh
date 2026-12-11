#!/bin/zsh
# Prevent new production monoliths and freeze every existing oversized file at its reviewed ceiling.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BUDGET="$ROOT/qa/baselines/module-size-debt.tsv"
MAX_LINES=500

usage() {
  print -u2 -- "usage: $0 [--root PATH] [--budget FILE] [--max-lines N]"
  exit 64
}

while (( $# > 0 )); do
  case "$1" in
    --root)
      (( $# >= 2 )) || usage
      ROOT="$(cd "$2" && pwd)"
      shift 2
      ;;
    --budget)
      (( $# >= 2 )) || usage
      BUDGET="$2"
      shift 2
      ;;
    --max-lines)
      (( $# >= 2 )) || usage
      MAX_LINES="$2"
      shift 2
      ;;
    *) usage ;;
  esac
done

[[ "$MAX_LINES" == <-> && "$MAX_LINES" -gt 0 ]] || {
  print -u2 -- "module_size_invalid_default: $MAX_LINES"
  exit 64
}
[[ -f "$BUDGET" ]] || {
  print -u2 -- "module_size_missing_budget: $BUDGET"
  exit 66
}

typeset -A ceilings
typeset -A targets
typeset -A actions
line_number=0
while IFS=$'\t' read -r debt_path ceiling target action; do
  line_number=$((line_number + 1))
  [[ -z "$debt_path" || "$debt_path" == \#* || "$debt_path" == "path" ]] && continue
  if [[ "$debt_path" == /* || "$debt_path" == *".."* || -n "${ceilings[$debt_path]-}" ]]; then
    print -u2 -- "module_size_invalid_budget_path: line=$line_number path=$debt_path"
    exit 65
  fi
  if [[ "$ceiling" != <-> || "$target" != <-> || "$ceiling" -le "$MAX_LINES" \
        || "$target" -gt "$MAX_LINES" || "$target" -ge "$ceiling" || -z "$action" ]]; then
    print -u2 -- "module_size_invalid_budget_row: line=$line_number path=$debt_path"
    exit 65
  fi
  ceilings[$debt_path]="$ceiling"
  targets[$debt_path]="$target"
  actions[$debt_path]="$action"
done < "$BUDGET"

fail=0
typeset -A observed

source_roots=(
  core/src
  core/include
  transport/src
  transport/include
  linux/src
  linux/native
  mac/Sources
  harmony/entry/src/main/ets
  harmony/entry/src/main/cpp
  harmony/entry/src/free
  harmony/entry/src/standard
  android/app/src/main
  android/app/src/free
  android/app/src/standard
  android/protocol/src/main
  android/protocol/src/test
  android/protocol/src/testFixtures
  android/core-wire/include
  android/core-wire/src
  android/core-wire/tests
  windows/src
  ipados/App
  ipados/Sources
  proto/conformance
  tools
)

for source_root in "${source_roots[@]}"; do
  [[ -d "$ROOT/$source_root" ]] || continue
  while IFS= read -r -d '' file; do
    relative="${file#$ROOT/}"
    lines="$(wc -l < "$file" | tr -d '[:space:]')"
    observed[$relative]="$lines"
    if (( lines > MAX_LINES )) && [[ -z "${ceilings[$relative]-}" ]]; then
      print -u2 -- "module_size_new_oversized: path=$relative lines=$lines limit=$MAX_LINES"
      fail=1
    fi
  done < <(
    find "$ROOT/$source_root" -type f \
      \( -name '*.rs' -o -name '*.swift' -o -name '*.ets' -o -name '*.ts' \
         -o -name '*.kt' -o -name '*.java' -o -name '*.c' -o -name '*.cc' \
         -o -name '*.cpp' -o -name '*.h' -o -name '*.hpp' -o -name '*.m' \
         -o -name '*.mm' -o -name '*.sh' -o -name '*.zsh' -o -name '*.rb' \
         -o -name '*.py' -o -name '*.mjs' \) -print0
  )
done

for debt_path in ${(k)ceilings}; do
  if [[ -z "${observed[$debt_path]-}" ]]; then
    print -u2 -- "module_size_missing_debt_file: path=$debt_path"
    fail=1
    continue
  fi
  lines="${observed[$debt_path]}"
  if (( lines <= MAX_LINES )); then
    print -u2 -- "module_size_stale_exemption: path=$debt_path lines=$lines limit=$MAX_LINES"
    fail=1
  elif (( lines > ceilings[$debt_path] )); then
    print -u2 -- "module_size_debt_grew: path=$debt_path lines=$lines ceiling=${ceilings[$debt_path]} target=${targets[$debt_path]}"
    fail=1
  fi
done

(( fail == 0 )) || exit 1
print -- "ok: module size budget (limit=$MAX_LINES debt=${#ceilings})"
