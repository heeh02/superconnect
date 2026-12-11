use super::support::{has_ready, Pair};
use crate::session::UiEvent;
use superconnect_core::media_recovery::{
    encode_video_config_wire_v1, VideoCodecV1, VideoConfigWireV1, VideoHdrModeV1,
};
use superconnect_core::wire::{
    encode_frame, encode_video_meta, VideoFrameMeta, FRAME_HEADER_SIZE, VIDEO_META_V2_SIZE,
};

#[test]
fn authenticated_plaintext_after_record_activation_is_rejected() {
    let mut pair = Pair::new(7, 70);
    pair.start();
    pair.pump(true);
    assert!(pair.ready());
    assert!(has_ready(&pair.receiver_events));

    let meta = VideoFrameMeta {
        is_synthetic: false,
        is_keyframe: true,
        source_frame_id: 1,
        capture_time_ms: 1,
        access_unit_seq: 1,
        stream_epoch: 1,
    };
    let annex_b = [0, 0, 0, 1, 0x65, 0x88];
    let mut video = vec![0; VIDEO_META_V2_SIZE];
    encode_video_meta(&meta, 2, &mut video).unwrap();
    video.extend_from_slice(&annex_b);
    let mut plaintext = vec![0; FRAME_HEADER_SIZE + video.len()];
    encode_frame(1, 0, &video, &mut plaintext).unwrap();

    pair.deliver_to_receiver(&plaintext, false);
    assert!(pair.receiver.is_closed());
    assert!(!pair.receiver.is_ready());
    assert!(!pair
        .receiver_events
        .iter()
        .any(|event| matches!(event, UiEvent::Video { .. })));
}

#[test]
fn video_control_before_capability_commit_is_rejected() {
    let mut pair = Pair::new(7, 70);
    pair.start();
    pair.pump(false);
    let (generation, operation) = pair.pairing_request().unwrap();
    pair.approve(generation, operation, true);

    // Receiver sends auth_ack followed by its encrypted capability profile.
    let hello_ack_and_secret = super::support::drain_batch(&mut pair.receiver_to_source).unwrap();
    pair.deliver_to_source(&hello_ack_and_secret);
    let auth = super::support::drain_batch(&mut pair.source_to_receiver).unwrap();
    pair.deliver_to_receiver(&auth, false);
    assert_eq!(
        pair.receiver.connection.session_phase(),
        superconnect_core::session::SessionPhase::CapabilityCommit
    );

    // Complete the final auth write at Source, but hold capability messages in the links.
    let auth_ack = pair.receiver_to_source.pop_front().unwrap();
    pair.deliver_to_source(&auth_ack);
    assert_eq!(
        pair.source.connection.session_phase(),
        superconnect_core::session::SessionPhase::CapabilityCommit
    );

    // Let the receiver authenticate and process the Source profile so record counters stay ordered.
    let source_profile = pair.source_to_receiver.pop_front().unwrap();
    pair.deliver_to_receiver(&source_profile, false);
    assert!(!pair.receiver.is_ready());

    let json = encode_video_config_wire_v1(VideoConfigWireV1 {
        codec: VideoCodecV1::H264,
        width: 640,
        height: 480,
        hdr: VideoHdrModeV1::Off,
        low_latency: true,
        refresh_rate: 60,
    })
    .unwrap();
    let premature = pair
        .source
        .connection
        .seal_outbound(0, 0, json.as_bytes())
        .unwrap();
    pair.deliver_to_receiver(&premature, false);

    assert!(pair.receiver.is_closed());
    assert!(!pair.receiver.is_ready());
    assert!(!has_ready(&pair.receiver_events));
    assert!(!pair
        .receiver_events
        .iter()
        .any(|event| matches!(event, UiEvent::VideoConfig(_))));
}

#[test]
fn h264_only_adapter_rejects_hevc_only_caps_update() {
    let mut pair = Pair::new(7, 70);
    pair.start();
    pair.pump(true);
    assert!(pair.ready());

    let update = superconnect_core::control_envelope::ControlCapsUpdateV1 {
        codecs: 2,
        screen_width: 1280,
        screen_height: 720,
        scale: None,
        refresh_rate: None,
        refresh_rate_max: None,
        pen: None,
        hdr_hlg: None,
        hdr_pq: None,
    };
    let json = superconnect_core::encode_control_caps_update_v1(update).unwrap();
    let frame = pair
        .receiver
        .connection
        .seal_outbound(0, 0, json.as_bytes())
        .unwrap();
    pair.deliver_to_source(&frame);

    assert!(pair.source.is_closed());
    assert!(!pair.source.is_ready());
    assert!(!pair
        .source_events
        .iter()
        .any(|event| matches!(event, UiEvent::PeerCapabilitiesUpdated(_))));
}
