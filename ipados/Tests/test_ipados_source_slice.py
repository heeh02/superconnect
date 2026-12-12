#!/usr/bin/env python3
"""Focused source-role composition fixture for the iPadOS pre-network slice."""

from __future__ import annotations

import re
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]
ADAPTER = ROOT / "ipados/Sources/SuperconnectIPadAdapter"
PBX = ROOT / "ipados/SuperconnectIPad.xcodeproj/project.pbxproj"
APP = ROOT / "ipados/App/SuperconnectIPadApp.swift"
FULLSCREEN = ROOT / "ipados/App/IPadFullscreenPresentation.swift"
SOURCE_COMPOSITION = ROOT / "ipados/App/IPadSourceComposition.swift"
SOURCE_CONNECTION_COMPOSITION = ROOT / "ipados/App/IPadSourceConnectionComposition.swift"
SOURCE_PRESENTATION = ROOT / "ipados/App/IPadSourcePresentation.swift"


def require(condition: bool, message: str) -> None:
    if not condition:
        raise SystemExit(f"ipados_source_fixture_failed:{message}")


def main() -> None:
    project = PBX.read_text(encoding="utf-8")
    app = APP.read_text(encoding="utf-8")
    fullscreen = FULLSCREEN.read_text(encoding="utf-8")
    source_composition = SOURCE_COMPOSITION.read_text(encoding="utf-8")
    source_connection_composition = SOURCE_CONNECTION_COMPOSITION.read_text(encoding="utf-8")
    source_presentation = SOURCE_PRESENTATION.read_text(encoding="utf-8")
    source_product = source_composition + "\n" + source_connection_composition
    expected_sources = (
        "IPadSourceScreenCapture.swift",
        "IPadSourceH264Encoder.swift",
        "IPadSourceMediaPipeline.swift",
        "IPadSourceCaptureOwner.swift",
        "IPadSourceReceiverDiscovery.swift",
        "IPadSourceConnectionRecoveryOwner.swift",
        "IPadSourceMediaRecoveryOwner.swift",
        "IPadReceiverMediaRecovery.swift",
    )
    for name in expected_sources:
        require(
            f"{name} in Sources" in project,
            f"product_sources_missing:{name}",
        )
        require((ADAPTER / name).is_file(), f"source_file_missing:{name}")

    encoder = (ADAPTER / "IPadSourceH264Encoder.swift").read_text(encoding="utf-8")
    pipeline = (ADAPTER / "IPadSourceMediaPipeline.swift").read_text(encoding="utf-8")
    owner = (ADAPTER / "IPadSourceCaptureOwner.swift").read_text(encoding="utf-8")
    capture = (ADAPTER / "IPadSourceScreenCapture.swift").read_text(encoding="utf-8")
    session_auth = (ADAPTER / "IPadSourceSessionAuthentication.swift").read_text(encoding="utf-8")
    source_session = (ADAPTER / "IPadSourceSession.swift").read_text(encoding="utf-8")
    source_ingress = (ADAPTER / "IPadSourceSessionIngress.swift").read_text(encoding="utf-8")
    core_abi = (ADAPTER / "IPadCoreABI.swift").read_text(encoding="utf-8")
    responder = (ADAPTER / "IPadResponderSession.swift").read_text(encoding="utf-8")
    discovery = (ADAPTER / "IPadSourceReceiverDiscovery.swift").read_text(encoding="utf-8")
    connection_recovery = (ADAPTER / "IPadSourceConnectionRecoveryOwner.swift").read_text(
        encoding="utf-8"
    )
    media_recovery = (ADAPTER / "IPadSourceMediaRecoveryOwner.swift").read_text(
        encoding="utf-8"
    )
    receiver_recovery = (ADAPTER / "IPadReceiverMediaRecovery.swift").read_text(
        encoding="utf-8"
    )
    require(
        SOURCE_CONNECTION_COMPOSITION.is_file()
        and "IPadSourceConnectionComposition.swift in Sources" in project,
        "product_sources_missing:IPadSourceConnectionComposition.swift",
    )
    require(not (ADAPTER / "IPadScreenCaptureSource.swift").exists(),
            "old_screen_capture_path_present")
    require(not (ADAPTER / "IPadBonjourDiscovery.swift").exists(),
            "old_bonjour_path_present")
    require("IPadScreenCaptureSource.swift" not in project,
            "old_screen_capture_pbx_reference_present")
    require("IPadBonjourDiscovery.swift" not in project,
            "old_bonjour_pbx_reference_present")

    for token in (
        "import VideoToolbox",
        "VTCompressionSessionCreate",
        "VTCompressionSessionEncodeFrame",
        "VTCompressionSessionCompleteFrames",
        "VTCompressionSessionInvalidate",
        "CMVideoFormatDescriptionGetH264ParameterSetAtIndex",
        "CMBlockBufferGetDataPointer",
        "kVTEncodeFrameOptionKey_ForceKeyFrame",
        "CVPixelBufferGetWidth",
        "CVPixelBufferGetHeight",
        "pixelBufferDimensions",
    ):
        require(token in encoder, f"encoder_symbol_missing:{token}")
    require("DispatchQueue(label:" in encoder, "encoder_queue_missing")
    require("queue.sync" in encoder and "queue.async" in encoder, "encoder_queue_ownership_missing")
    require("callbackQueue.sync" not in encoder, "encoder_callback_queue_self_wait")
    require("AVCC" in encoder and "Annex" in encoder, "encoder_format_conversion_missing")
    require("stop" in encoder and "deinit" in encoder, "encoder_cleanup_missing")
    require("reconfigure" not in encoder.lower(), "encoder_dynamic_reconfigure_present")
    require("fallback" not in encoder.lower(), "encoder_dynamic_fallback_present")
    require("kVTCompressionPropertyKey_MaxFrameDelayCount" in encoder,
            "encoder_frame_delay_bound_missing")
    require("NSNumber(value: 0)" in encoder, "encoder_frame_delay_zero_missing")
    require("kVTPropertyNotSupportedErr" in encoder,
            "encoder_unsupported_property_allowlist_missing")
    require("allowUnsupported && propertyStatus == kVTPropertyNotSupportedErr" in encoder,
            "encoder_unsupported_property_scope_missing")

    for token in (
        "IPadSourceScreenCapture",
        "IPadSourceH264Encoder",
        "onSampleBuffer",
        "onCancel",
        "encode(sampleBuffer:",
        "stop()",
        "terminal()",
        "onEncodedUnit",
    ):
        require(token in pipeline, f"pipeline_wiring_missing:{token}")
    require("userDidRequestCapture" in pipeline, "pipeline_user_action_entry_missing")
    require("capture.presentSystemPicker()" in pipeline, "pipeline_picker_call_missing")
    require("capture.onCancel" in pipeline, "pipeline_cancellation_wiring_missing")
    require("captureCancelled" in pipeline, "pipeline_cancellation_handler_missing")
    require("state = .idle" in pipeline, "pipeline_cancellation_idle_reset_missing")
    require("stopToIdle(onlyIfAwaitingPicker: false)" in pipeline,
            "pipeline_stop_idle_path_missing")
    require("stopToIdle(onlyIfAwaitingPicker: true)" in pipeline,
            "pipeline_cancel_idle_path_missing")
    require("capture.stop()" in pipeline and "encoder.stop()" in pipeline,
            "pipeline_stop_capture_encoder_missing")
    require("terminal()" in pipeline and "deinit" in pipeline,
            "pipeline_terminal_cleanup_missing")
    require("capture.onSampleBuffer = nil" in pipeline and "encoder.onOutput = nil" in pipeline,
            "pipeline_terminal_callback_clear_missing")
    require("state == .idle" in pipeline and "capture.presentSystemPicker()" in pipeline,
            "pipeline_explicit_restart_guard_missing")
    require("IPadSourceScreenCapture(width: width, height: height)" in pipeline,
            "pipeline_capture_dimensions_not_shared")
    user_action_start = pipeline.index("@MainActor\n    public func userDidRequestCapture()")
    user_action_end = pipeline.index("\n    public func requestKeyframe()", user_action_start)
    user_action_body = pipeline[user_action_start:user_action_end]
    require("Task.detached" in user_action_body, "encoder_start_not_off_main_actor")
    require(
        user_action_body.index("encoder.start()") > user_action_body.index("Task.detached"),
        "main_actor_direct_encoder_start",
    )
    require("MainActor.run" in user_action_body, "start_completion_not_returned_to_main_actor")
    require("startSucceeded" in pipeline and "startFailed" in pipeline,
            "encoder_start_completion_bridge_missing")
    require("activeOperationID" in pipeline and "operationID" in pipeline,
            "capture_start_operation_token_missing")
    start_success = pipeline.index("@MainActor\n    private func startSucceeded")
    schedule_stop = pipeline.index("private func scheduleEncoderStop", start_success)
    start_failure = pipeline.index("@MainActor\n    private func startFailed", schedule_stop)
    start_success_body = pipeline[start_success:schedule_stop]
    schedule_stop_body = pipeline[schedule_stop:start_failure]
    start_failure_end = pipeline.index("\n    private func captureCancelled", start_failure)
    start_failure_body = pipeline[start_failure:start_failure_end]
    require("state == .awaitingPicker" in start_success_body,
            "picker_success_state_guard_missing")
    require("activeOperationID == operationID" in start_success_body,
            "picker_success_operation_guard_missing")
    require("capture.presentSystemPicker()" in start_success_body,
            "picker_success_owner_missing")
    state_sync_start = start_success_body.index("stateQueue.sync")
    state_sync_end = start_success_body.index("\n        if decision.shouldStop", state_sync_start)
    require("capture.presentSystemPicker()" not in start_success_body[state_sync_start:state_sync_end],
            "picker_called_inside_state_queue")
    require("if decision.shouldPresent" in start_success_body,
            "picker_not_called_from_main_actor_outer_scope")
    require("scheduleEncoderStop()" in start_success_body and
            "scheduleEncoderStop()" in start_failure_body,
            "stale_encoder_stop_not_deferred")
    require("encoder.stop()" not in start_success_body and
            "encoder.stop()" not in start_failure_body,
            "main_actor_stale_encoder_stop_present")
    require("Task.detached" in schedule_stop_body and "encoder.stop()" in schedule_stop_body,
            "deferred_encoder_stop_worker_missing")
    require("activeOperationID = nil" in pipeline,
            "stop_terminal_operation_invalidation_missing")

    require("userDidRequestCapture" in owner, "owner_user_action_missing")
    require("pipeline.userDidRequestCapture()" in owner, "owner_pipeline_invocation_missing")
    require("presentSystemPicker()" not in owner, "owner_bypasses_picker_ownership")
    require("let owner = IPadCanonicalCapability(" in session_auth,
            "legacy_source_capability_owner_missing")
    require("try owner.start(generation: sessionGeneration)" in session_auth,
            "legacy_source_capability_start_missing")
    require("onKeyframeRequested" in source_session,
            "source_recovery_effect_missing")
    require("SC_CONTROL_KIND_REQUEST_KEYFRAME_V1" in source_ingress and
            "IPadMediaRecoveryWire.decodeKeyframeRequest(payload)" in source_ingress,
            "typed_source_recovery_control_missing")
    require("sc_keyframe_request_wire_decode_v1" in media_recovery,
            "rust_keyframe_request_decoder_missing")
    require("sc_connection_recovery_new_v1" in connection_recovery,
            "canonical_connection_recovery_owner_missing")
    require("peerMediaRecoveryVersion = hello.media_recovery_version" in source_ingress,
            "peer_media_recovery_negotiation_not_retained")
    require(source_ingress.count("peerMediaRecoveryVersion == 1") >= 3,
            "source_media_recovery_not_gated_by_negotiated_v1")
    require("value.media_recovery_version = 1" in responder,
            "receiver_media_recovery_capability_not_declared")
    for token in (
        "IPadSourceConnectionRecoveryOwner",
        "endpointObserved(",
        "dialStarted(",
        "dialSucceeded(",
        "connectionLost(",
        "executeConnectionRecovery",
    ):
        require(token in source_product,
                f"source_connection_recovery_composition_missing:{token}")
    require("onPathAvailability" in discovery and
            "pathAvailabilityChanged" in source_product,
            "source_connection_recovery_has_no_real_path_fact")
    require(".hostPort(" in source_presentation,
            "manual_endpoint_selection_missing")
    require("ipadosSourceShouldObserveEndpoint(" in source_connection_composition and
            "if available && !refreshedDiscovery" in source_connection_composition and
            "observeSelectedEndpoint()" in source_connection_composition,
            "manual_endpoint_not_observed_when_path_is_available")
    require("discoveredEndpoints.contains" in connection_recovery,
            "source_connection_recovery_invented_endpoint_observation")
    require("transaction.append(videoFrame)" in source_session and
            "transport.send(outbound)" in source_session,
            "recovery_anchor_video_not_one_writer_transaction")
    require("mediaRecovery.localSubmitted(recoveryIdentity)" in source_session,
            "source_recovery_actual_write_completion_missing")
    require("SC_MEDIA_RECOVERY_STATE_ANCHOR_REQUESTED" in source_ingress,
            "source_recovery_idr_not_limited_to_anchor_requested")
    pause_start = source_ingress.index("case .pause, .resume:")
    pause_end = source_ingress.index("case .requestAnchor:", pause_start)
    require("break" in source_ingress[pause_start:pause_end],
            "reliable_tcp_chain_was_paused_during_recovery")
    require("sendControl(IPadMediaRecoveryWire.encode(.anchor" not in source_ingress,
            "recovery_anchor_sent_as_separate_control_write")
    require("IPadMediaRecoveryWire.decode(payload, expected: .anchor)" in receiver_recovery,
            "receiver_anchor_canonical_decode_missing")
    require("decoderAccepted(" in receiver_recovery and
            "decoderOutput(" in receiver_recovery,
            "receiver_native_decoder_feedback_missing")
    require("sc_media_recovery_new_v1" not in receiver_recovery and
            "SC_MEDIA_RECOVERY_EVENT_LOCAL_SUBMITTED" not in receiver_recovery,
            "receiver_invented_source_recovery_authority")
    require("createdCapture?.requestKeyframe()" in source_product,
            "source_encoder_recovery_effect_not_wired")
    recovery_callback = source_product.index("createdSession.onKeyframeRequested")
    terminal_callback = source_product.index("createdSession.onTerminal", recovery_callback)
    require("Task { @MainActor" not in source_product[recovery_callback:terminal_callback],
            "source_encoder_recovery_effect_hops_to_main_actor")
    validated = app.index("try IPadCoreABI.validate()")
    require(validated < app.index("sourceComposition?.startDiscovery()") < app.index("startReceiver()"),
            "discovery_and_receiver_must_follow_core_validation")
    ready = source_product.index("createdSession.onMediaReady")
    start_capture = source_product.index("self.startCaptureIfAuthorized()", ready)
    require("self.session === createdSession" in source_product[ready:start_capture],
            "stale_session_can_trigger_capture")
    failure = source_product.index("createdCapture.onError")
    report_error = source_product.index("self.captureFailed(error)", failure)
    require("self.capture === createdCapture" in source_product[failure:report_error],
            "stale_capture_can_stop_replacement")
    lifecycle = (APP.parent / "IPadReceiverLifecycle.swift").read_text(encoding="utf-8")
    listener_state = lifecycle.index("created.onState")
    render_state = lifecycle.index("self.listenerState(state)", listener_state)
    require("self.listener === created" in lifecycle[listener_state:render_state],
            "retired_listener_can_overwrite_status")
    reset_start = app.index("    func resetVideoPipeline")
    reset_end = app.index("\n    private func sendProgressFeedbackIfDue", reset_start)
    reset = app[reset_start:reset_end]
    require("exitFullscreenForReceiverInterruption()" in reset,
            "receiver_reset_does_not_exit_fullscreen")
    require(reset.index("exitFullscreenForReceiverInterruption()") <
            reset.index("hasDecodedFrame = false"),
            "receiver_frame_loss_precedes_fullscreen_exit")
    require("func exitFullscreenForReceiverInterruption()" in fullscreen and
            "isFullscreen = false" in fullscreen,
            "fullscreen_interruption_exit_missing")
    require("self.guiState =" not in fullscreen,
            "fullscreen_exit_overwrites_receiver_recovery_state")

    require("didCancelFor" in capture, "capture_cancellation_callback_missing")
    require("cancellationHandler" in capture, "capture_cancellation_handler_missing")
    require("private var startGeneration: UInt64 = 0" in capture,
            "capture_start_generation_missing")
    require("startGeneration = nextGeneration(startGeneration)" in capture,
            "capture_generation_invalidation_missing")
    require("generation: UInt64" in capture and "isCurrentStart" in capture,
            "capture_generation_guard_missing")
    require("if !published" in capture and "try? await created.stopCapture()" in capture,
            "stale_capture_cleanup_missing")
    require("guard startGeneration == generation else { return nil }" in capture,
            "stale_capture_error_suppression_missing")
    require("configuration.width = captureWidth" in capture,
            "capture_width_not_configured")
    require("configuration.height = captureHeight" in capture,
            "capture_height_not_configured")
    require("capture: IPadSourceScreenCapture? = nil" in owner,
            "owner_default_capture_is_not_dimension_bound")
    require(capture.count("@unchecked Sendable") == 2,
            "capture_sendable_boundary_count")
    require("private final class IPadPreparedStreamTransfer: @unchecked Sendable" in capture,
            "prepared_stream_transfer_missing")
    unchecked_classes = re.findall(
        r"(?:private|public) final class ([A-Za-z0-9_]+)[^{]*@unchecked Sendable",
        capture,
    )
    require(unchecked_classes == ["IPadPreparedStreamTransfer", "IPadSourceScreenCapture"],
            "capture_sendable_boundary_spread")
    require("nonisolated(unsafe)" not in capture,
            "capture_unsafe_isolation_present")
    transfer_start = capture.index("private final class IPadPreparedStreamTransfer")
    transfer_end = capture.index("/// Foreground iPad screen source", transfer_start)
    transfer = capture[transfer_start:transfer_end]
    require("let stream: SCStream" in transfer and "let replacing: SCStream?" in transfer,
            "prepared_stream_transfer_fields_missing")
    require("SCContentFilter" not in transfer and "var " not in transfer,
            "prepared_stream_transfer_not_minimal_immutable")
    update_start = capture.index("didUpdateWith filter: SCContentFilter")
    update_end = capture.index("public func contentSharingPickerStartDidFailWithError", update_start)
    update = capture[update_start:update_end]
    task_start = update.index("Task { [weak self, transfer]")
    for token in ("SCStreamConfiguration()", "SCStream(filter: filter",
                  "created.addStreamOutput"):
        require(update.index(token) < task_start,
                f"filter_not_consumed_before_task:{token}")
    require("filter" not in update[task_start:],
            "non_sendable_filter_crosses_task")
    require(
        re.search(r"@MainActor\s+public func presentSystemPicker", capture) is not None,
        "capture_picker_not_main_actor",
    )
    for token in ("NWBrowser", ".bonjour(type:", "NWEndpoint", "onUpdate"):
        require(token in discovery, f"discovery_symbol_missing:{token}")
    require("bonjourWithTXTRecord" not in discovery,
            "discovery_reads_txt_record")
    for source, label in ((pipeline, "pipeline"), (owner, "owner")):
        require(
            re.search(r"@MainActor\s+public func userDidRequestCapture", source) is not None,
            f"{label}_gesture_not_main_actor",
        )

    all_slice = "\n".join((encoder, pipeline, owner))
    for forbidden in (
        "NWConnection",
        "NWListener",
        "URLSession",
        "SC-RECORD",
        "sc_secure_connection",
        "sc_capability",
        "source = true",
        "source=true",
    ):
        require(forbidden not in all_slice, f"unfinished_claim_or_transport:{forbidden}")
    require(
        not re.search(r"\b(capability|transport|plaintext)\s*[:=]", all_slice, re.IGNORECASE),
        "unfinished_protocol_or_capability_field",
    )

    print("ipados_source_fixture_ok")


if __name__ == "__main__":
    main()
