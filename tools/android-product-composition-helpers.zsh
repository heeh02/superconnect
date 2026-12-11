#!/bin/zsh
# Shared exact-text primitives for the Android final-APK composition gate.

require_text() {
  local file="$1" needle="$2" diagnostic="$3"
  if ! grep -Fq -- "$needle" "$file"; then
    print -u2 -- "$diagnostic: $needle"
    return 1
  fi
}

forbid_text() {
  local file="$1" needle="$2" diagnostic="$3"
  if grep -Fq -- "$needle" "$file"; then
    print -u2 -- "$diagnostic: $needle"
    return 1
  fi
}

require_native_symbol() {
  local file="$1" needle="$2" diagnostic="$3"
  if ! /usr/bin/awk -v needle="$needle" '$NF == needle { found = 1 } END { exit !found }' \
    "$file"; then
    print -u2 -- "$diagnostic: $needle"
    return 1
  fi
}

require_exact_native_symbol_surface() {
  local file="$1" needle="$2" prefix="$3"
  local exact_count surface_count
  exact_count="$(/usr/bin/awk -v needle="$needle" '$NF == needle { count++ } END { print count + 0 }' "$file")"
  surface_count="$(/usr/bin/awk -v prefix="$prefix" 'index($NF, prefix) == 1 { count++ } END { print count + 0 }' "$file")"
  if [[ "$exact_count" == 0 ]]; then
    print -u2 -- "android_product_missing_core_abi_observer_symbol: $needle"
    return 1
  fi
  if [[ "$exact_count" != 1 || "$surface_count" != 1 ]]; then
    print -u2 -- "android_product_invalid_core_abi_observer_surface: exact=$exact_count surface=$surface_count"
    return 1
  fi
}
