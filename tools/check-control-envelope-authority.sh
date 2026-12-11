#!/bin/zsh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"

PYTHONDONTWRITEBYTECODE=1 python3 "$ROOT/tools/generate-control-envelope-bindings.py" --check
"$ROOT/tools/with-rust-toolchain.sh" cargo test --manifest-path "$ROOT/core/Cargo.toml" \
  --test control_envelope --test control_envelope_ffi --no-fail-fast
node --experimental-transform-types --no-warnings \
  "$ROOT/harmony/entry/src/test/ControlEnvelopeRuntimeFixture.mjs"

for source in \
  "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/SessionFrameRouter.kt" \
  "$ROOT/android/app/src/standard/kotlin/com/superconnect/receiver/StandardSourceSessionDriver.kt"; do
  if rg -q 'JSONObject|optString\("type"|Regex\(.*receiver_progress' "$source"; then
    print -u2 -- "android_parallel_control_classifier: $source"
    exit 1
  fi
done
if rg -q 'control_json::string\([^\n]*"type"|#include "core/control_json.hpp"' \
  "$ROOT/windows/src/core/receiver_session.cpp"; then
  print -u2 -- 'windows_parallel_control_classifier'
  exit 1
fi
windows_product_sources="$(sed -n \
  '/^add_library(superconnect_windows_core/,/^)/p' "$ROOT/windows/CMakeLists.txt")"
if print -r -- "$windows_product_sources" | rg -q 'src/core/control_json.cpp'; then
  print -u2 -- 'windows_generic_json_linked_to_product'
  exit 1
fi
if rg -q 'JSON\.parse|msg\.type|indexOf\(.capability_intent|sendControlText' \
  "$ROOT/harmony/entry/src/main/ets/session/Session.ets" \
  "$ROOT/harmony/entry/src/main/ets/transport" \
  "$ROOT/harmony/entry/src/main/ets/services/connection/role/ReceiverConnection.ets"; then
  print -u2 -- 'harmony_parallel_control_authority'
  exit 1
fi
if rg -q 'JSONSerialization\.jsonObject|object\["type"\]|func sendControl\(' \
  "$ROOT/mac/Sources/SuperconnectCore/Session.swift" \
  "$ROOT/mac/Sources/SuperconnectCore/Session+ControlEnvelope.swift"; then
  print -u2 -- 'mac_parallel_control_authority'
  exit 1
fi

print -- 'control_envelope_authority_ok: Rust typed classification and generated bindings own shipping routes'
