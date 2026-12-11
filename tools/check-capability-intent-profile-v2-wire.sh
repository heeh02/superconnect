#!/bin/zsh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
"$ROOT/tools/with-rust-toolchain.sh" cargo test --locked \
  --manifest-path "$ROOT/core/Cargo.toml" \
  --test capability_intent_profile_v2_wire
python3 "$ROOT/tools/check-mac-wire-source-closure.py" --codec-only

"$ROOT/mac/test-core-active.sh" --disable-sandbox \
  --filter PortableCapabilityIntentProfileWireCodecTests

bash "$ROOT/tools/check-android-capability-intent-profile-v2-wire.sh"
zsh "$ROOT/tools/check-windows-capability-intent-profile-v2-wire.sh"

rg -q 'handleCapabilityIntentProfile\(payload\)' \
  "$ROOT/harmony/entry/src/main/ets/session/Session.ets" || {
  print -u2 -- "harmony_capability_intent_profile_v2_missing_active_session_ingress"
  exit 1
}
for profile_type in ProductCapabilityProfileV2 PeerCapabilityProfileV2; do
  rg -q "$profile_type" \
    "$ROOT/harmony/entry/src/main/ets/session/CapabilityIntentProfileV2WireCodec.ets" || {
    print -u2 -- "harmony_capability_intent_profile_v2_missing_typed_product_peer_boundary"
    exit 1
  }
done

python3 "$ROOT/tools/check-harmony-capability-intent-codec-authority.py" --self-test \
  "$ROOT/harmony/entry/src/main/cpp/CoreCapabilityIntentV2ActiveNapi.cpp" \
  "$ROOT/harmony/entry/src/main/ets/session/CapabilityIntentV2WireCodec.ets" \
  "$ROOT/harmony/entry/src/main/ets/session/CapabilityIntentProfileV2WireCodec.ets"

rg -q 'receiveIntentProfile\(payload:' \
  "$ROOT/mac/Sources/SuperconnectCore/RustCapabilityNegotiationDriver.swift" || {
  print -u2 -- "mac_capability_intent_profile_v2_missing_active_session_ingress"
  exit 1
}

print -- "capability intent profile v2 matches shared vectors; typed Mac, Harmony, Android, and Windows paths are active"
