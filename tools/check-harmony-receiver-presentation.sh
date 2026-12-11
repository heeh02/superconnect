#!/bin/zsh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
FIXTURE="$ROOT/harmony/entry/src/test/ReceiverPresentationFixture.mjs"
ACTIVE_FIXTURE="$ROOT/harmony/entry/src/test/CoreReceiverPresentationRuntimeFixture.mjs"
PRESENTATION="$ROOT/harmony/entry/src/main/ets/presentation/CoreReceiverPresentationRuntime.ets"
PRESENTATION_TYPES="$ROOT/harmony/entry/src/main/ets/presentation/ReceiverPresentationTypes.ets"
PRESENTATION_COPY="$ROOT/harmony/entry/src/main/ets/presentation/ReceiverPresentationCopy.ets"
PRESENTATION_ORACLE="$ROOT/harmony/entry/src/test/ReceiverPresentationCompatibilityOracle.ets"
PAGE="$ROOT/harmony/entry/src/main/ets/pages/Index.ets"
INSPECTOR_FIXTURE="$ROOT/harmony/entry/src/test/ReceiverSessionInspectorFixture.mjs"
INSPECTOR="$ROOT/harmony/entry/src/main/ets/presentation/ReceiverSessionInspector.ets"
CONTROL_PANEL="$ROOT/harmony/entry/src/main/ets/ui/ControlPanel.ets"
FULLSCREEN_EXIT="$ROOT/harmony/entry/src/main/ets/ui/FullscreenExitHandle.ets"
FULLSCREEN_EDGES="$ROOT/harmony/entry/src/main/ets/ui/FullscreenEdgeHandles.ets"
DECODER_PIPELINE="$ROOT/harmony/entry/src/main/cpp/video_decoder_pipeline.cpp"
OPTICAL_SCHEMA="$ROOT/qa/contracts/optical-presentation-evidence-v1.schema.json"
OPTICAL_TRUST="$ROOT/qa/trust/optical-reviewers-v1.json"

node --experimental-transform-types --no-warnings "$FIXTURE"
node --experimental-transform-types --no-warnings "$ACTIVE_FIXTURE"
node --experimental-transform-types --no-warnings "$INSPECTOR_FIXTURE"
python3 -m unittest tools.tests.test_optical_presentation_evidence

[[ ! -e "$PRESENTATION_ORACLE" ]] || {
  print -u2 -- 'harmony_presentation_compatibility_oracle_retained'
  exit 1
}
if rg -q '\bReceiverPresentationCompatibilityOracle\b' "$ROOT/harmony/entry/src/test"; then
  print -u2 -- 'harmony_presentation_compatibility_oracle_identifier_retained'
  exit 1
fi
if [[ -e "$ROOT/harmony/entry/src/main/ets/presentation/ReceiverPresentation.ets" ]] ||
   rg -q 'class ReceiverPresentationModel|switch \(fact\.kind\)' \
     "$ROOT/harmony/entry/src/main/ets"; then
  print -u2 -- 'harmony_presentation_platform_reducer_is_production'
  exit 1
fi
rg -q 'CoreReceiverPresentationRuntime' \
  "$ROOT/harmony/entry/src/main/ets/services/ConnectionManager.ets" || {
  print -u2 -- 'harmony_core_receiver_presentation_runtime_not_active'
  exit 1
}
for call in coreReceiverPresentationAbiVersion coreReceiverPresentationNew \
  coreReceiverPresentationApply coreReceiverPresentationSnapshot coreReceiverPresentationFree; do
  rg -q "$call" "$PRESENTATION" || {
    print -u2 -- "harmony_core_receiver_presentation_call_missing: $call"
    exit 1
  }
done
for native_source in CoreReceiverPresentationActiveBridge.cpp CoreReceiverPresentationNapi.cpp; do
  rg -q "$native_source" "$ROOT/harmony/entry/src/main/cpp/CMakeLists.txt" || {
    print -u2 -- "harmony_core_receiver_presentation_native_source_missing: $native_source"
    exit 1
  }
done

for fact in ListenerRebinding AdmissionAwaitingApproval SessionReady MediaConfigured \
  MediaAwaitingAnchor MediaAnchorDecoded MediaRecoveryStarted MediaDegraded MediaFailed \
  InputLocal InputRemote; do
  rg -q "PresentationFactKind\.${fact}" "$ROOT/harmony/entry/src/main/ets" || {
    print -u2 -- "harmony_presentation_fact_not_active: $fact"
    exit 1
  }
done

if rg -q 'ConnectionStatus|statusLabel\(|statusColor\(' "$PAGE"; then
  print -u2 -- 'harmony_page_uses_legacy_status_projection'
  exit 1
fi
if rg -q 'receiverPresentationCopy|ReceiverPresentationCopy' \
  "$ROOT/harmony/entry/src/main/ets/services" "$ROOT/harmony/entry/src/main/ets/transport"; then
  print -u2 -- 'harmony_presentation_copy_drives_runtime'
  exit 1
fi
rg -q 'presentationOwnerId' \
  "$ROOT/harmony/entry/src/main/ets/transport/TcpClientSocketOwner.ets" || {
  print -u2 -- 'harmony_presentation_pending_client_can_replace_active_ui'
  exit 1
}
MEDIA_RUNTIME="$ROOT/harmony/entry/src/main/ets/services/connection/role/ReceiverMediaRuntime.ets"
rg -q 'snapshot.phase === ReceiverProgressPhase.Active' "$MEDIA_RUNTIME" || {
  print -u2 -- 'harmony_presentation_missing_one_shot_anchor_projection'
  exit 1
}
if rg -q 'PresentationFactKind\.MediaAnchorPresented' "$MEDIA_RUNTIME"; then
  print -u2 -- 'harmony_presentation_fakes_presented_from_media_runtime'
  exit 1
fi
rg -q 'OH_VideoDecoder_RenderOutputBuffer\(codec, index\)' "$DECODER_PIPELINE" || {
  print -u2 -- 'harmony_render_submission_boundary_missing'
  exit 1
}
rg -q 'SharedReceiverProgressOwner\(\)\.EndObservation' "$DECODER_PIPELINE" || {
  print -u2 -- 'harmony_unproven_render_observation_not_retired'
  exit 1
}
if rg -q 'SC_RECEIVER_PROGRESS_EVENT_PRESENTED|recordPresented|MediaAnchorPresented' \
  "$DECODER_PIPELINE" "$ROOT/harmony/entry/src/main/cpp/DecoderEventNapi.cpp"; then
  print -u2 -- 'harmony_decoder_submission_fakes_presented'
  exit 1
fi
for evidence_contract in "$OPTICAL_SCHEMA" "$OPTICAL_TRUST"; do
  [[ -f "$evidence_contract" ]] || {
    print -u2 -- "harmony_optical_evidence_contract_missing: $evidence_contract"
    exit 1
  }
done
python3 - "$OPTICAL_TRUST" <<'PY'
import json, sys
trust = json.load(open(sys.argv[1], encoding="utf-8"))
assert trust.get("contract") == {
    "name": "superconnect.optical-reviewer-trust", "version": 1,
}, "unexpected optical reviewer trust contract"
assert isinstance(trust.get("reviewers"), list), "reviewers must be an array"
for reviewer in trust["reviewers"]:
    assert reviewer.get("independent") is True and reviewer.get("status") == "active"
    assert not reviewer.get("id", "").startswith("fixture"), "test reviewer cannot enter production trust"
PY
if rg -q 'if \(outcome\.streaming\)' "$MEDIA_RUNTIME"; then
  print -u2 -- 'harmony_presentation_runs_on_every_video_frame'
  exit 1
fi
if rg -q 'Right Alt|Harmony source|系统级自由窗口' \
  "$ROOT/harmony/entry/src/main/ets"; then
  print -u2 -- 'harmony_presentation_claims_unimplemented_platform_behavior'
  exit 1
fi
rg -q 'onBackPress\(\): boolean' "$PAGE" || {
  print -u2 -- 'harmony_presentation_missing_single_window_back_contract'
  exit 1
}
rg -q 'FullscreenEdgeHandles' "$PAGE" || {
  print -u2 -- 'harmony_receiver_edge_exit_not_composed'
  exit 1
}
rg -q 'FullscreenExitHandle' "$FULLSCREEN_EDGES" || {
  print -u2 -- 'harmony_receiver_edge_exit_not_owned_by_edge_chrome'
  exit 1
}
rg -q 'ReceiverDisplayModeContract\.edgeExitReveal' "$FULLSCREEN_EXIT" || {
  print -u2 -- 'harmony_receiver_edge_exit_not_using_shared_contract'
  exit 1
}
if rg -q 'createWindow|createSubWindow|showWindow' \
  "$PAGE" "$ROOT/harmony/entry/src/main/ets/entryability/EntryAbility.ets"; then
  print -u2 -- 'harmony_presentation_opens_additional_window'
  exit 1
fi

rg -q 'receiverInspector\(this\.presentation, this\.receiverProgress\)' "$PAGE" || {
  print -u2 -- 'harmony_session_inspector_not_bound_to_page_snapshots'
  exit 1
}
rg -q 'return receiverSessionInspector\(snapshot, progress\)' \
  "$ROOT/harmony/entry/src/main/ets/ui/ReceiverPageProjection.ets" || {
  print -u2 -- 'harmony_session_inspector_projection_not_bound_to_canonical_owner'
  exit 1
}
rg -q "this\.Section\('协同状态'\)" "$CONTROL_PANEL" || {
  print -u2 -- 'harmony_session_inspector_not_visible_in_control_panel'
  exit 1
}
rg -q "presented: '未提供 · 待系统证据'" "$INSPECTOR" || {
  print -u2 -- 'harmony_session_inspector_fakes_presented_evidence'
  exit 1
}
rg -q 'Theme\.canvas.*Theme\.outline|Theme\.outline.*Theme\.canvas' "$CONTROL_PANEL" || {
  print -u2 -- 'harmony_session_inspector_not_using_warm_shared_theme'
  exit 1
}
if rg -q 'coreReceiverProgress|send\(|setCaptureEnabled|publishProgress|applyPresentation' "$INSPECTOR"; then
  print -u2 -- 'harmony_session_inspector_drives_runtime'
  exit 1
fi

for source in "$PRESENTATION" "$PRESENTATION_TYPES" "$PRESENTATION_COPY"; do
  lines="$(wc -l < "$source" | tr -d '[:space:]')"
  (( lines <= 500 )) || {
    print -u2 -- "harmony_presentation_oversized: $source:$lines"
    exit 1
  }
done
inspector_lines="$(wc -l < "$INSPECTOR" | tr -d '[:space:]')"
(( inspector_lines <= 500 )) || {
  print -u2 -- "harmony_session_inspector_oversized: $inspector_lines"
  exit 1
}

print -- 'ok: Harmony typed receiver presentation is active, one-way and platform-honest'
