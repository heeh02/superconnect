#!/bin/zsh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
"$ROOT/tools/with-rust-toolchain.sh" cargo test --locked \
  --manifest-path "$ROOT/core/Cargo.toml" \
  --test capability_intent_v2_wire
python3 "$ROOT/tools/check-mac-wire-source-closure.py" --codec-only

"$ROOT/mac/test-core-active.sh" --disable-sandbox \
  --filter PortableCapabilityIntentWireCodecTests

"$ROOT/tools/check-android-capability-intent-v2-wire.sh"
zsh "$ROOT/tools/check-windows-capability-intent-v2-wire.sh"

rg -q 'handleCapabilityIntent\(payload\)' \
  "$ROOT/harmony/entry/src/main/ets/session/Session.ets" || {
  print -u2 -- "harmony_capability_intent_v2_missing_active_session_ingress"
  exit 1
}
python3 "$ROOT/tools/check-harmony-capability-intent-codec-authority.py" --self-test \
  "$ROOT/harmony/entry/src/main/cpp/CoreCapabilityIntentV2ActiveNapi.cpp" \
  "$ROOT/harmony/entry/src/main/ets/session/CapabilityIntentV2WireCodec.ets" \
  "$ROOT/harmony/entry/src/main/ets/session/CapabilityIntentProfileV2WireCodec.ets"
if rg -q 'CapabilityIntentV2Shadow|coreCapabilityIntentV2Shadow' \
  "$ROOT/harmony/entry/src/main/ets/session" "$ROOT/harmony/entry/src/main/cpp"; then
  print -u2 -- "harmony_capability_intent_v2_contains_shadow_path"
  exit 1
fi

rg -q 'receiveIntent\(payload:' \
  "$ROOT/mac/Sources/SuperconnectCore/RustCapabilityNegotiationDriver.swift" || {
  print -u2 -- "mac_capability_intent_v2_missing_active_session_ingress"
  exit 1
}

print -- "capability intent v2 transaction wire matches shared vectors; Mac, Harmony, Android, and Windows are active"
