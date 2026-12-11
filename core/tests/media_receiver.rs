use std::num::NonZeroU64;
use superconnect_core::media_recovery::*;

fn nz(value: u64) -> NonZeroU64 {
    NonZeroU64::new(value).unwrap()
}
fn anchor(decoder: u64, epoch: u64, recovery: u64, frame: u64) -> ReceiverAnchorBinding {
    ReceiverAnchorBinding {
        decoder_generation: nz(decoder),
        identity: ReceiverAnchorIdentity {
            stream_epoch: nz(epoch),
            recovery_id: nz(recovery),
            source_frame_id: nz(frame),
        },
    }
}
fn frame(decoder: u64, epoch: u64, frame: u64, keyframe: bool) -> MediaReceiverEvent {
    MediaReceiverEvent::Frame {
        decoder_generation: nz(decoder),
        stream_epoch: nz(epoch),
        source_frame_id: nz(frame),
        keyframe,
    }
}
fn ordinary(receiver: &mut ScMediaReceiver, decoder: u64, epoch: u64) {
    assert_eq!(
        receiver.apply(frame(decoder, epoch, 1, true)),
        MediaReceiverResult::Ignored(MediaReceiverIgnore::NoCorrelation)
    );
}

#[test]
fn marker_cannot_establish_epoch_or_replace_it_numerically() {
    let mut r = ScMediaReceiver::new(nz(1));
    let wrong = anchor(2, 999, 90, 500);
    assert_eq!(
        r.apply(MediaReceiverEvent::Marker(wrong)),
        MediaReceiverResult::Pending(wrong)
    );
    assert_eq!(
        r.apply(frame(1, 7, 2, true)),
        MediaReceiverResult::RejectedEpoch
    );
    // Provisional high identifiers cannot poison the first verified epoch's watermark.
    let good = anchor(1, 7, 1, 3);
    assert_eq!(
        r.apply(MediaReceiverEvent::Marker(good)),
        MediaReceiverResult::Armed(good)
    );
    assert_eq!(
        r.apply(MediaReceiverEvent::Marker(wrong)),
        MediaReceiverResult::RejectedEpoch
    );
    assert_eq!(
        r.apply(frame(1, 7, 3, true)),
        MediaReceiverResult::Bound(good)
    );
}

#[test]
fn pending_promotion_returns_target_decoder_and_requires_bound_completion() {
    let mut r = ScMediaReceiver::new(nz(10));
    let a = anchor(11, 7, 1, 9);
    assert_eq!(
        r.apply(MediaReceiverEvent::Marker(a)),
        MediaReceiverResult::Pending(a)
    );
    assert!(matches!(
        r.apply(MediaReceiverEvent::Accepted(a)),
        MediaReceiverResult::Ignored(_)
    ));
    assert_eq!(
        r.apply(frame(10, 7, 9, true)),
        MediaReceiverResult::Bound(a)
    );
    assert_eq!(
        r.apply(MediaReceiverEvent::Accepted(anchor(10, 7, 1, 9))),
        MediaReceiverResult::Ignored(MediaReceiverIgnore::StaleDecoder)
    );
    assert_eq!(
        r.apply(MediaReceiverEvent::Accepted(a)),
        MediaReceiverResult::AcceptedAck(a)
    );
    assert_eq!(
        r.apply(MediaReceiverEvent::Output(a)),
        MediaReceiverResult::OutputAck(a)
    );
}

#[test]
fn failed_submission_can_retry_without_reset_or_duplicate_marker_side_effect() {
    let mut r = ScMediaReceiver::new(nz(1));
    ordinary(&mut r, 1, 7);
    let a = anchor(2, 7, 1, 10);
    assert_eq!(
        r.apply(MediaReceiverEvent::Marker(a)),
        MediaReceiverResult::Armed(a)
    );
    assert_eq!(
        r.apply(frame(2, 7, 10, true)),
        MediaReceiverResult::Bound(a)
    );
    // Native ProcessInput failed: no Accepted event. Duplicate marker cannot re-arm/reset.
    assert_eq!(
        r.apply(MediaReceiverEvent::Marker(a)),
        MediaReceiverResult::Ignored(MediaReceiverIgnore::DuplicateOrOlder)
    );
    assert_eq!(
        r.apply(frame(2, 7, 10, true)),
        MediaReceiverResult::Bound(a)
    );
    assert_eq!(
        r.apply(MediaReceiverEvent::Output(a)),
        MediaReceiverResult::Ignored(MediaReceiverIgnore::OutOfOrder)
    );
    assert_eq!(
        r.apply(MediaReceiverEvent::Accepted(a)),
        MediaReceiverResult::AcceptedAck(a)
    );
    assert!(matches!(
        r.apply(MediaReceiverEvent::Marker(a)),
        MediaReceiverResult::Ignored(_)
    ));
    assert!(matches!(
        r.apply(MediaReceiverEvent::Accepted(a)),
        MediaReceiverResult::Ignored(_)
    ));
    assert_eq!(
        r.apply(MediaReceiverEvent::Output(a)),
        MediaReceiverResult::OutputAck(a)
    );
    assert!(matches!(
        r.apply(MediaReceiverEvent::Output(a)),
        MediaReceiverResult::Ignored(_)
    ));
    assert!(matches!(
        r.apply(MediaReceiverEvent::Marker(a)),
        MediaReceiverResult::Ignored(_)
    ));
}

#[test]
fn timeout_reanchor_same_recovery_higher_frame_fences_old_callback() {
    let mut r = ScMediaReceiver::new(nz(1));
    ordinary(&mut r, 1, 7);
    let old = anchor(1, 7, 3, 10);
    r.apply(MediaReceiverEvent::Marker(old));
    r.apply(frame(1, 7, 10, true));
    r.apply(MediaReceiverEvent::Accepted(old));
    let next = anchor(1, 7, 3, 11);
    assert_eq!(
        r.apply(MediaReceiverEvent::Marker(next)),
        MediaReceiverResult::Armed(next)
    );
    assert!(matches!(
        r.apply(MediaReceiverEvent::Output(old)),
        MediaReceiverResult::Ignored(_)
    ));
    assert!(matches!(
        r.apply(MediaReceiverEvent::Marker(old)),
        MediaReceiverResult::Ignored(_)
    ));
    assert_eq!(
        r.apply(frame(1, 7, 11, true)),
        MediaReceiverResult::Bound(next)
    );
    assert_eq!(
        r.apply(MediaReceiverEvent::Accepted(next)),
        MediaReceiverResult::AcceptedAck(next)
    );
    assert_eq!(
        r.apply(MediaReceiverEvent::Output(next)),
        MediaReceiverResult::OutputAck(next)
    );
}

#[test]
fn independent_decoder_reset_keeps_epoch_and_completed_watermark() {
    let mut r = ScMediaReceiver::new(nz(1));
    ordinary(&mut r, 1, 7);
    let a = anchor(1, 7, 3, 10);
    r.apply(MediaReceiverEvent::Marker(a));
    r.apply(frame(1, 7, 10, true));
    r.apply(MediaReceiverEvent::Accepted(a));
    r.apply(MediaReceiverEvent::Output(a));
    assert_eq!(
        r.apply(MediaReceiverEvent::DecoderReset(nz(2))),
        MediaReceiverResult::Reset
    );
    assert!(matches!(
        r.apply(MediaReceiverEvent::Marker(anchor(2, 7, 3, 10))),
        MediaReceiverResult::Ignored(MediaReceiverIgnore::DuplicateOrOlder)
    ));
    assert_eq!(
        r.apply(MediaReceiverEvent::Marker(anchor(3, 8, 4, 20))),
        MediaReceiverResult::RejectedEpoch
    );
    assert!(matches!(
        r.apply(MediaReceiverEvent::Output(a)),
        MediaReceiverResult::Ignored(_)
    ));
    let next = anchor(2, 7, 3, 11);
    assert_eq!(
        r.apply(MediaReceiverEvent::Marker(next)),
        MediaReceiverResult::Armed(next)
    );
}

#[test]
fn reset_pending_and_stale_first_frame_cannot_lock_epoch() {
    let mut r = ScMediaReceiver::new(nz(1));
    r.apply(MediaReceiverEvent::Marker(anchor(3, 90, 1, 1)));
    assert_eq!(
        r.apply(MediaReceiverEvent::DecoderReset(nz(2))),
        MediaReceiverResult::Reset
    );
    assert_eq!(
        r.apply(frame(1, 90, 1, true)),
        MediaReceiverResult::Ignored(MediaReceiverIgnore::StaleDecoder)
    );
    ordinary(&mut r, 2, 7);
    let a = anchor(2, 7, 1, 10);
    assert_eq!(
        r.apply(MediaReceiverEvent::Marker(a)),
        MediaReceiverResult::Armed(a)
    );
}

#[test]
fn only_exact_keyframe_binds_and_marker_alone_cannot_ack() {
    let mut r = ScMediaReceiver::new(nz(1));
    ordinary(&mut r, 1, 7);
    let a = anchor(1, 7, 1, 10);
    r.apply(MediaReceiverEvent::Marker(a));
    assert_eq!(
        r.apply(MediaReceiverEvent::Accepted(a)),
        MediaReceiverResult::Ignored(MediaReceiverIgnore::OutOfOrder)
    );
    for event in [frame(1, 7, 9, true), frame(1, 7, 10, false)] {
        assert_eq!(
            r.apply(event),
            MediaReceiverResult::Ignored(MediaReceiverIgnore::FrameMismatch)
        );
    }
    assert_eq!(
        r.apply(frame(1, 7, 10, true)),
        MediaReceiverResult::Bound(a)
    );
    assert!(matches!(
        r.apply(MediaReceiverEvent::Accepted(anchor(1, 7, 2, 10))),
        MediaReceiverResult::Ignored(_)
    ));
    assert_eq!(
        r.apply(MediaReceiverEvent::Accepted(a)),
        MediaReceiverResult::AcceptedAck(a)
    );
}

#[test]
fn pending_nonmatching_first_frame_arms_without_claiming_bound() {
    let mut r = ScMediaReceiver::new(nz(1));
    let a = anchor(2, 7, 1, 10);
    r.apply(MediaReceiverEvent::Marker(a));
    assert_eq!(
        r.apply(frame(1, 7, 9, false)),
        MediaReceiverResult::Armed(a)
    );
    assert_eq!(
        r.apply(MediaReceiverEvent::Accepted(a)),
        MediaReceiverResult::Ignored(MediaReceiverIgnore::OutOfOrder)
    );
    assert_eq!(
        r.apply(frame(2, 7, 10, true)),
        MediaReceiverResult::Bound(a)
    );
}

#[test]
fn old_marker_target_and_old_reset_do_not_mutate_active_transaction() {
    let mut r = ScMediaReceiver::new(nz(2));
    ordinary(&mut r, 2, 7);
    let a = anchor(3, 7, 1, 10);
    r.apply(MediaReceiverEvent::Marker(a));
    assert_eq!(
        r.apply(MediaReceiverEvent::Marker(anchor(2, 7, 99, 999))),
        MediaReceiverResult::Ignored(MediaReceiverIgnore::StaleDecoder)
    );
    assert_eq!(
        r.apply(MediaReceiverEvent::DecoderReset(nz(3))),
        MediaReceiverResult::Ignored(MediaReceiverIgnore::StaleDecoder)
    );
    assert_eq!(
        r.apply(frame(3, 7, 10, true)),
        MediaReceiverResult::Bound(a)
    );
}

#[test]
fn new_binding_can_reuse_peer_epoch_and_tuple_without_global_order() {
    for epoch in [u64::MAX, 1] {
        let mut r = ScMediaReceiver::new(nz(1));
        ordinary(&mut r, 1, epoch);
        let a = anchor(1, epoch, 1, 1);
        assert_eq!(
            r.apply(MediaReceiverEvent::Marker(a)),
            MediaReceiverResult::Armed(a)
        );
    }
}
