use super::support::{has_ready, Pair};
use crate::session::{DriverError, UiEvent};
use superconnect_core::control_envelope::ControlCapsUpdateV1;
use superconnect_core::media_recovery::{KeyframeRequestReasonV1, VideoConfigWireV1};
use superconnect_core::receiver_progress::ReceiverProgressWireV1;
use superconnect_core::wire::{VideoFrameMeta, VIDEO_META_V2_SIZE};
use superconnect_core::{encode_control_caps_update_v1, encode_video_meta};

#[test]
fn explicit_enrollment_auth_record_capabilities_media_close_and_known_key_reconnect() {
    let mut pair = Pair::new(7, 70);
    pair.start();

    // The Source contributes no owner to ScAdmission; only the local Receiver is pending.
    assert_eq!(pair.admission.lock().unwrap().pending_len(), 1);
    assert_eq!(pair.admission.lock().unwrap().active_owner(), None);
    assert!(!pair
        .source_events
        .iter()
        .any(|event| matches!(event, UiEvent::ArmAdmissionTimer { .. })));

    pair.pump(false);
    let (generation, operation) = pair.pairing_request().expect("receiver must ask the UI");
    assert!(!pair.ready());
    assert!(!has_ready(&pair.source_events));
    assert!(!has_ready(&pair.receiver_events));
    assert!(pair.load_source_secret().is_none());
    assert!(pair.load_receiver_secret().is_none());

    pair.approve(generation, operation, true);
    pair.pump(false);
    assert!(pair.ready());
    assert!(pair.both_ready_events());

    let active = pair.admission.lock().unwrap().active_owner();
    assert_eq!(active, Some(pair.receiver.owner));
    assert_ne!(active, Some(pair.source.owner));
    assert_eq!(pair.admission.lock().unwrap().pending_len(), 0);

    let source_secret = pair
        .load_source_secret()
        .expect("source credential persisted after Core request");
    let receiver_secret = pair
        .load_receiver_secret()
        .expect("receiver credential persisted after Core request");
    assert_eq!(*source_secret, *receiver_secret);

    let config = VideoConfigWireV1 {
        codec: superconnect_core::media_recovery::VideoCodecV1::H264,
        width: 640,
        height: 480,
        hdr: superconnect_core::media_recovery::VideoHdrModeV1::Off,
        low_latency: true,
        refresh_rate: 60,
    };
    let output = {
        let (source, queue) = (&mut pair.source, &mut pair.source_to_receiver);
        source.send_video_config(config, |frame| {
            queue.push_back(frame.to_vec());
            Ok(())
        })
    };
    assert_eq!(output.error, None);
    pair.source_events.extend(output.events);
    pair.pump(false);
    assert!(pair
        .receiver_events
        .iter()
        .any(|event| matches!(event, UiEvent::VideoConfig(v) if *v == config)));

    let meta = VideoFrameMeta {
        is_synthetic: false,
        is_keyframe: true,
        source_frame_id: 1,
        capture_time_ms: 25,
        access_unit_seq: 1,
        stream_epoch: 7,
    };
    let annex_b = [0, 0, 0, 1, 0x65, 0x88, 0x84];
    let output = {
        let (source, queue) = (&mut pair.source, &mut pair.source_to_receiver);
        source.send_video(meta, &annex_b, |frame| {
            queue.push_back(frame.to_vec());
            Ok(())
        })
    };
    assert_eq!(output.error, None);
    pair.source_events.extend(output.events);
    pair.pump(false);
    assert!(pair
        .source_events
        .iter()
        .any(|event| matches!(event, UiEvent::Streaming)));
    assert!(pair.receiver_events.iter().any(|event| matches!(
        event, UiEvent::Video { meta: received, annex_b: bytes } if *received == meta && bytes == &annex_b
    )));

    let output = {
        let (source, queue) = (&mut pair.source, &mut pair.source_to_receiver);
        source.send_ping(9, Some(1234), |frame| {
            queue.push_back(frame.to_vec());
            Ok(())
        })
    };
    assert_eq!(output.error, None);
    pair.source_events.extend(output.events);
    pair.pump(false);
    assert!(pair.source_events.iter().any(|event| matches!(
        event,
        UiEvent::Pong {
            sequence: 9,
            t0: Some(1234),
            ..
        }
    )));

    let progress = ReceiverProgressWireV1 {
        session_generation: 70,
        decoder_generation: 3,
        stage_counts: [4, 4, 3, 2],
        latest_source_frame_ids: [1, 1, 1, 1],
        awaiting_keyframe: false,
    };
    let stale_progress = ReceiverProgressWireV1 {
        session_generation: 7,
        ..progress
    };
    let stale = pair
        .receiver
        .send_receiver_progress(stale_progress, |_| Ok(()));
    assert_eq!(stale.error, Some(DriverError::StaleGeneration));
    assert!(pair.receiver_to_source.is_empty());

    let output = {
        let (receiver, queue) = (&mut pair.receiver, &mut pair.receiver_to_source);
        receiver.send_receiver_progress(progress, |frame| {
            queue.push_back(frame.to_vec());
            Ok(())
        })
    };
    assert_eq!(output.error, None);
    pair.receiver_events.extend(output.events);
    pair.pump(false);
    assert!(pair.source_events.iter().any(|event| matches!(
        event, UiEvent::ReceiverProgress(value) if *value == progress
    )));

    let output = {
        let (receiver, queue) = (&mut pair.receiver, &mut pair.receiver_to_source);
        receiver.request_keyframe(KeyframeRequestReasonV1::DecoderError, |frame| {
            queue.push_back(frame.to_vec());
            Ok(())
        })
    };
    assert_eq!(output.error, None);
    pair.receiver_events.extend(output.events);
    pair.pump(false);
    assert!(pair.source_events.iter().any(|event| matches!(
        event,
        UiEvent::KeyframeRequested(KeyframeRequestReasonV1::DecoderError)
    )));

    let update = ControlCapsUpdateV1 {
        codecs: 1,
        screen_width: 1280,
        screen_height: 720,
        scale: Some(1.0),
        refresh_rate: Some(60),
        refresh_rate_max: Some(60),
        pen: None,
        hdr_hlg: None,
        hdr_pq: None,
    };
    let json = encode_control_caps_update_v1(update).unwrap();
    let frame = pair
        .receiver
        .connection
        .seal_outbound(0, 0, json.as_bytes())
        .unwrap();
    pair.deliver_to_source(&frame);
    assert!(pair.source_events.iter().any(|event| matches!(
        event, UiEvent::PeerCapabilitiesUpdated(value) if *value == update
    )));

    let output = {
        let (source, queue) = (&mut pair.source, &mut pair.source_to_receiver);
        source.graceful_close(|frame| {
            queue.push_back(frame.to_vec());
            Ok(())
        })
    };
    pair.source_events.extend(output.events);
    pair.pump(false);
    assert!(pair.source.is_closed());
    assert!(pair.receiver.is_closed());
    assert!(pair
        .receiver_events
        .iter()
        .any(|event| matches!(event, UiEvent::PeerBye)));
    let output = pair.source.transport_closed(|_| Ok(()));
    pair.source_events.extend(output.events);
    let output = pair.receiver.transport_closed(|_| Ok(()));
    pair.receiver_events.extend(output.events);
    assert!(pair.source.is_closed() && pair.receiver.is_closed());
    assert_eq!(pair.admission.lock().unwrap().pending_len(), 0);
    assert_eq!(pair.admission.lock().unwrap().active_owner(), None);

    let mut reconnect = Pair::from_existing(
        8,
        71,
        pair.source_identity.clone(),
        pair.receiver_identity.clone(),
        pair.source_credentials.clone(),
        pair.receiver_credentials.clone(),
        pair.admission.clone(),
    );
    reconnect.start();
    reconnect.pump(false);
    assert!(reconnect.ready());
    assert!(reconnect.both_ready_events());
    assert!(reconnect.pairing_request().is_none());
    assert!(reconnect
        .receiver_events
        .iter()
        .all(|event| !matches!(event, UiEvent::PairingRequested { .. })));
    assert_eq!(
        reconnect.admission.lock().unwrap().active_owner(),
        Some(reconnect.receiver.owner)
    );
    assert_ne!(
        reconnect.admission.lock().unwrap().active_owner(),
        Some(reconnect.source.owner)
    );

    let mut header = [0_u8; VIDEO_META_V2_SIZE];
    assert_eq!(
        encode_video_meta(&meta, 2, &mut header),
        Ok(VIDEO_META_V2_SIZE)
    );
}
