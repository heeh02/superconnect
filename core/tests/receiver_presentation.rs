use serde_json::Value;
use superconnect_core::receiver_presentation::*;

fn parse_reason(value: Option<&str>) -> ReceiverPresentationReason {
    match value.unwrap_or("none") {
        "none" => ReceiverPresentationReason::None,
        "wireless_endpoint_changed" => ReceiverPresentationReason::WirelessEndpointChanged,
        "decoder_fatal" => ReceiverPresentationReason::DecoderFatal,
        "udp_fallback" => ReceiverPresentationReason::UdpFallback,
        other => panic!("unknown vector reason: {other}"),
    }
}

fn event(value: &Value) -> ReceiverPresentationEvent {
    let generation = value["generation"].as_u64().unwrap_or(0);
    let first = value["first"].as_u64().unwrap_or(0) as u32;
    let second = value["second"].as_u64().unwrap_or(0) as u32;
    let reason = parse_reason(value["reason"].as_str());
    match value["kind"].as_str().unwrap() {
        "listener_starting" => ReceiverPresentationEvent::ListenerStarting,
        "listener_listening" => ReceiverPresentationEvent::ListenerListening,
        "listener_rebinding" => ReceiverPresentationEvent::ListenerRebinding {
            reason,
            another_route_ready: first != 0,
        },
        "admission_accepted" => ReceiverPresentationEvent::AdmissionAccepted { generation },
        "admission_awaiting_approval" => {
            ReceiverPresentationEvent::AdmissionAwaitingApproval { generation }
        }
        "admission_authenticated" => {
            ReceiverPresentationEvent::AdmissionAuthenticated { generation }
        }
        "session_ready" => ReceiverPresentationEvent::SessionReady { generation },
        "session_closed" => ReceiverPresentationEvent::SessionClosed { generation },
        "media_configured" => ReceiverPresentationEvent::MediaConfigured {
            generation,
            width: first,
            height: second,
        },
        "media_anchor_decoded" => ReceiverPresentationEvent::MediaAnchorDecoded { generation },
        "media_recovery_started" => {
            ReceiverPresentationEvent::MediaRecoveryStarted { generation, reason }
        }
        "media_degraded" => ReceiverPresentationEvent::MediaDegraded { generation, reason },
        "input_remote" => ReceiverPresentationEvent::InputRemote { generation },
        other => panic!("unknown vector event: {other}"),
    }
}

fn phase(value: ReceiverPresentationPhase) -> &'static str {
    match value {
        ReceiverPresentationPhase::Idle => "idle",
        ReceiverPresentationPhase::Listening => "listening",
        ReceiverPresentationPhase::Authenticating => "authenticating",
        ReceiverPresentationPhase::AwaitingApproval => "awaiting_approval",
        ReceiverPresentationPhase::PreparingMedia => "preparing_media",
        ReceiverPresentationPhase::AwaitingAnchor => "awaiting_anchor",
        ReceiverPresentationPhase::Streaming => "streaming",
        ReceiverPresentationPhase::Recovering => "recovering",
        ReceiverPresentationPhase::Degraded => "degraded",
        ReceiverPresentationPhase::Failed => "failed",
    }
}

fn control(value: ReceiverControlOwnership) -> &'static str {
    match value {
        ReceiverControlOwnership::Unavailable => "unavailable",
        ReceiverControlOwnership::Local => "local",
        ReceiverControlOwnership::Arming => "arming",
        ReceiverControlOwnership::Remote => "remote",
        ReceiverControlOwnership::Releasing => "releasing",
    }
}

fn tone(value: ReceiverPresentationTone) -> &'static str {
    match value {
        ReceiverPresentationTone::Neutral => "neutral",
        ReceiverPresentationTone::Busy => "busy",
        ReceiverPresentationTone::Waiting => "waiting",
        ReceiverPresentationTone::Success => "success",
        ReceiverPresentationTone::Failure => "failure",
    }
}

fn reason(value: ReceiverPresentationReason) -> &'static str {
    match value {
        ReceiverPresentationReason::None => "none",
        ReceiverPresentationReason::WirelessEndpointChanged => "wireless_endpoint_changed",
        ReceiverPresentationReason::ListenerRetry => "listener_retry",
        ReceiverPresentationReason::ListenerBindFailed => "listener_bind_failed",
        ReceiverPresentationReason::DecoderBacklog => "decoder_backlog",
        ReceiverPresentationReason::DecoderInputFailure => "decoder_input_failure",
        ReceiverPresentationReason::DecoderFatal => "decoder_fatal",
        ReceiverPresentationReason::DecoderRebuildFailed => "decoder_rebuild_failed",
        ReceiverPresentationReason::UdpFallback => "udp_fallback",
        ReceiverPresentationReason::SessionClosed => "session_closed",
        ReceiverPresentationReason::SessionFailed => "session_failed",
        ReceiverPresentationReason::SoftwareVideoPath => "software_video_path",
        ReceiverPresentationReason::InputFailure => "input_failure",
        ReceiverPresentationReason::ApprovalRejected => "approval_rejected",
    }
}

fn action(value: ReceiverPresentationAction) -> &'static str {
    match value {
        ReceiverPresentationAction::None => "none",
        ReceiverPresentationAction::RebindWirelessListener => "rebind_wireless_listener",
        ReceiverPresentationAction::RetryListener => "retry_listener",
        ReceiverPresentationAction::RequestAnchor => "request_anchor",
        ReceiverPresentationAction::RebuildDecoderAndRequestAnchor => {
            "rebuild_decoder_and_request_anchor"
        }
        ReceiverPresentationAction::FallBackToReliableTransport => {
            "fall_back_to_reliable_transport"
        }
        ReceiverPresentationAction::ResumeListening => "resume_listening",
    }
}

#[test]
fn shared_receiver_presentation_vectors_are_authoritative() {
    let document: Value = serde_json::from_str(include_str!(
        "../../shared/lifecycle/receiver-presentation-vectors.json"
    ))
    .unwrap();
    assert_eq!(document["schemaVersion"], 1);
    for trace in document["traces"].as_array().unwrap() {
        let mut model = ScReceiverPresentation::new(ReceiverPresentationConfig {
            input_return_supported: true,
            initial_control: ReceiverControlOwnership::Unavailable,
        })
        .unwrap();
        let expected_acceptance = trace["accepted"].as_array().unwrap();
        for (index, input) in trace["events"].as_array().unwrap().iter().enumerate() {
            let update = model.apply(event(input));
            assert_eq!(
                update.accepted,
                expected_acceptance[index].as_bool().unwrap(),
                "{} event {index}",
                trace["name"].as_str().unwrap()
            );
        }
        let snapshot = model.snapshot();
        let expected = &trace["expected"];
        assert_eq!(phase(snapshot.phase), expected["phase"].as_str().unwrap());
        assert_eq!(
            control(snapshot.control),
            expected["control"].as_str().unwrap()
        );
        assert_eq!(tone(snapshot.tone), expected["tone"].as_str().unwrap());
        assert_eq!(
            reason(snapshot.reason),
            expected["reason"].as_str().unwrap()
        );
        assert_eq!(
            action(snapshot.action),
            expected["action"].as_str().unwrap()
        );
        assert_eq!(
            reason(snapshot.notice_reason),
            expected["noticeReason"].as_str().unwrap_or("none")
        );
        assert_eq!(
            action(snapshot.notice_action),
            expected["noticeAction"].as_str().unwrap_or("none")
        );
        assert_eq!(
            snapshot.generation,
            expected["generation"].as_u64().unwrap()
        );
        assert_eq!(
            snapshot.video_width,
            expected["videoWidth"].as_u64().unwrap() as u32
        );
        assert_eq!(
            snapshot.video_height,
            expected["videoHeight"].as_u64().unwrap() as u32
        );
        assert_eq!(
            snapshot.listener_ready,
            expected["listenerReady"].as_bool().unwrap()
        );
        assert_eq!(
            snapshot.anchor_decoded,
            expected["anchorDecoded"].as_bool().unwrap()
        );
        assert_eq!(
            snapshot.anchor_presented,
            expected["anchorPresented"].as_bool().unwrap()
        );
        assert_eq!(
            snapshot.shows_video,
            expected["showsVideo"].as_bool().unwrap()
        );
        assert!(model.invariants_hold());
    }
}

#[test]
fn duplicate_and_invalid_input_are_bounded_and_effect_free() {
    let mut model = ScReceiverPresentation::new(ReceiverPresentationConfig {
        input_return_supported: false,
        initial_control: ReceiverControlOwnership::Unavailable,
    })
    .unwrap();
    let first = model.apply(ReceiverPresentationEvent::ListenerStarting);
    assert!(first.accepted && first.changed);
    let duplicate = model.apply(ReceiverPresentationEvent::ListenerStarting);
    assert!(duplicate.accepted && !duplicate.changed);
    let unavailable = model.apply(ReceiverPresentationEvent::InputRemote { generation: 1 });
    assert!(!unavailable.accepted);
    assert_eq!(
        model.snapshot().control,
        ReceiverControlOwnership::Unavailable
    );
}
