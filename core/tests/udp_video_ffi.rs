use std::{
    mem::{align_of, offset_of, size_of},
    ptr, slice,
};
use superconnect_core::*;

fn view() -> ScUdpVideoBytesViewV1 {
    ScUdpVideoBytesViewV1 {
        struct_size: size_of::<ScUdpVideoBytesViewV1>() as u32,
        api_version: 1,
        data: ptr::null(),
        length: 0,
        is_keyframe: 0,
        reserved: 0,
    }
}

fn state() -> ScUdpVideoStateV1 {
    ScUdpVideoStateV1 {
        struct_size: size_of::<ScUdpVideoStateV1>() as u32,
        api_version: 1,
        needs_keyframe: 0,
        should_request_keyframe: 0,
        has_pending_epoch: 0,
        reserved: 0,
    }
}

#[test]
fn public_udp_layouts_are_stable_on_supported_64_bit_targets() {
    assert_eq!(size_of::<ScUdpVideoPacketInfoV1>(), 24);
    assert_eq!(align_of::<ScUdpVideoPacketInfoV1>(), 4);
    assert_eq!(offset_of!(ScUdpVideoPacketInfoV1, fragment_index), 16);
    assert_eq!(size_of::<ScUdpVideoBytesViewV1>(), 32);
    assert_eq!(align_of::<ScUdpVideoBytesViewV1>(), 8);
    assert_eq!(offset_of!(ScUdpVideoBytesViewV1, data), 8);
    assert_eq!(offset_of!(ScUdpVideoBytesViewV1, length), 16);
    assert_eq!(size_of::<ScUdpVideoStateV1>(), 24);
}

#[test]
fn probe_buffer_query_and_foreign_argument_checks() {
    unsafe {
        let mut needed = 0;
        assert_eq!(
            sc_udp_video_probe_encode_v1(7, ptr::null_mut(), 0, &mut needed),
            SC_BUFFER_TOO_SMALL
        );
        assert_eq!(needed, 7);
        let mut bytes = [0; 7];
        assert_eq!(
            sc_udp_video_probe_encode_v1(7, bytes.as_mut_ptr(), bytes.len(), &mut needed),
            SC_OK
        );
        let mut token = 0;
        assert_eq!(
            sc_udp_video_probe_decode_v1(bytes.as_ptr(), bytes.len(), &mut token),
            SC_OK
        );
        assert_eq!(token, 7);
        assert_eq!(
            sc_udp_video_probe_decode_v1(ptr::null(), 7, &mut token),
            SC_INVALID_ARGUMENT
        );
        assert_eq!(
            sc_udp_video_reassembler_new_v1(ptr::null_mut()),
            SC_INVALID_ARGUMENT
        );
        let mut invalid = view();
        invalid.api_version = 2;
        assert_eq!(
            sc_udp_video_reassembler_next_frame_v1(ptr::null_mut(), &mut invalid),
            SC_UNSUPPORTED_VERSION
        );
    }
}

#[test]
fn native_batch_views_and_epoch_barrier_use_the_same_record_bytes() {
    use superconnect_core::record_v1::{RecordDirection, RecordOpener, RecordSealer, RecordType};
    let mut sealer = RecordSealer::new(
        &[1; 32],
        &[2; 32],
        RecordDirection::InitiatorToResponder,
        7,
        1024,
    )
    .unwrap();
    let mut opener = RecordOpener::new(
        &[1; 32],
        &[2; 32],
        RecordDirection::InitiatorToResponder,
        7,
        1024,
    )
    .unwrap();
    let plaintext = b"encoded video access unit";
    let (_, record) = sealer.seal(RecordType::Video, 0, plaintext).unwrap();
    unsafe {
        let mut batch = ptr::null_mut();
        assert_eq!(
            sc_udp_video_packetize_v1(
                ptr::null(),
                0,
                record.as_ptr(),
                record.len(),
                100,
                9,
                0,
                13,
                &mut batch
            ),
            SC_OK
        );
        let mut owner = ptr::null_mut();
        assert_eq!(sc_udp_video_reassembler_new_v1(&mut owner), SC_OK);
        let mut status = state();
        let mut frame = view();
        let mut kind = 0;
        // The UDP record arrives before its TCP epoch control. It must not be published yet.
        for index in 0..sc_udp_video_packet_batch_count_v1(batch) {
            let mut packet = view();
            assert_eq!(
                sc_udp_video_packet_batch_get_v1(batch, index, &mut packet),
                SC_OK
            );
            assert_eq!(
                sc_udp_video_reassembler_ingest_v1(owner, packet.data, packet.length, &mut kind),
                SC_OK
            );
            assert_eq!(kind, SC_UDP_VIDEO_STALE);
        }
        assert_eq!(sc_udp_video_packet_batch_free_v1(batch), SC_OK);
        assert_eq!(
            sc_udp_video_reassembler_prepare_epoch_v1(owner, 9, 1, 100),
            SC_OK
        );
        assert_eq!(sc_udp_video_reassembler_state_v1(owner, &mut status), SC_OK);
        assert_eq!(status.has_pending_epoch, 1);
        assert_eq!(
            sc_udp_video_reassembler_next_frame_v1(owner, &mut frame),
            SC_NO_FRAME
        );
        let mut activated = 0;
        assert_eq!(
            sc_udp_video_reassembler_activate_epoch_v1(owner, &mut activated),
            SC_OK
        );
        assert_eq!(activated, 1);
        assert_eq!(
            sc_udp_video_reassembler_next_frame_v1(owner, &mut frame),
            SC_OK
        );
        let copy = slice::from_raw_parts(frame.data, frame.length).to_vec();
        assert_eq!(copy, record);
        assert_eq!(opener.open(&copy).unwrap().1, plaintext);
        assert!(opener.open(&copy).is_err()); // UDP reassembly never bypasses Record replay checks.
        assert_eq!(
            sc_udp_video_reassembler_next_frame_v1(owner, &mut frame),
            SC_NO_FRAME
        );
        assert_eq!(sc_udp_video_reassembler_reset_v1(owner), SC_OK);
        assert_eq!(sc_udp_video_reassembler_state_v1(owner, &mut status), SC_OK);
        assert_eq!((status.needs_keyframe, status.has_pending_epoch), (0, 0));
        assert_eq!(sc_udp_video_reassembler_free_v1(owner), SC_OK);
    }
}

#[test]
fn activation_drains_multiple_complete_frames_without_reentering_ingest() {
    unsafe {
        let mut owner = ptr::null_mut();
        assert_eq!(sc_udp_video_reassembler_new_v1(&mut owner), SC_OK);
        assert_eq!(
            sc_udp_video_reassembler_prepare_epoch_v1(owner, 1, 1, 0),
            SC_OK
        );
        for sequence in 0..2 {
            let bytes = [sequence as u8];
            let mut batch = ptr::null_mut();
            assert_eq!(
                sc_udp_video_packetize_v1(
                    ptr::null(),
                    0,
                    bytes.as_ptr(),
                    1,
                    sequence,
                    1,
                    0,
                    1200,
                    &mut batch
                ),
                SC_OK
            );
            let mut packet = view();
            assert_eq!(
                sc_udp_video_packet_batch_get_v1(batch, 0, &mut packet),
                SC_OK
            );
            let mut kind = 0;
            assert_eq!(
                sc_udp_video_reassembler_ingest_v1(owner, packet.data, packet.length, &mut kind),
                SC_OK
            );
            assert_eq!(kind, SC_UDP_VIDEO_INCOMPLETE);
            assert_eq!(sc_udp_video_packet_batch_free_v1(batch), SC_OK);
        }
        let mut activated = 0;
        assert_eq!(
            sc_udp_video_reassembler_activate_epoch_v1(owner, &mut activated),
            SC_OK
        );
        for expected in 0..2 {
            let mut frame = view();
            assert_eq!(
                sc_udp_video_reassembler_next_frame_v1(owner, &mut frame),
                SC_OK
            );
            assert_eq!(slice::from_raw_parts(frame.data, frame.length), &[expected]);
        }
        assert_eq!(
            sc_udp_video_reassembler_next_frame_v1(owner, &mut view()),
            SC_NO_FRAME
        );
        assert_eq!(sc_udp_video_reassembler_free_v1(owner), SC_OK);
    }
}

#[test]
fn reordered_ready_frames_drain_without_a_future_datagram() {
    let ten = udp_video::packetize(&[], b"ab", 10, 1, false, 1).unwrap();
    let eleven = udp_video::packetize(&[], b"next", 11, 1, false, 1200).unwrap();
    unsafe {
        let mut owner = ptr::null_mut();
        assert_eq!(sc_udp_video_reassembler_new_v1(&mut owner), SC_OK);
        assert_eq!(
            sc_udp_video_reassembler_prepare_epoch_v1(owner, 1, 1, 10),
            SC_OK
        );
        let mut activated = 0;
        assert_eq!(
            sc_udp_video_reassembler_activate_epoch_v1(owner, &mut activated),
            SC_OK
        );
        let mut kind = 0;
        for packet in [&ten[0], &eleven[0]] {
            assert_eq!(
                sc_udp_video_reassembler_ingest_v1(owner, packet.as_ptr(), packet.len(), &mut kind,),
                SC_OK
            );
            assert_eq!(kind, SC_UDP_VIDEO_INCOMPLETE);
        }
        // N's tail is the last network input. Both N and N+1 are now complete and contiguous.
        assert_eq!(
            sc_udp_video_reassembler_ingest_v1(owner, ten[1].as_ptr(), ten[1].len(), &mut kind,),
            SC_OK
        );
        assert_eq!(kind, SC_UDP_VIDEO_FRAME);
        let mut frames = Vec::new();
        for _ in 0..2 {
            let mut output = view();
            assert_eq!(
                sc_udp_video_reassembler_next_frame_v1(owner, &mut output),
                SC_OK,
                "a complete contiguous frame must not wait for a future datagram"
            );
            frames.push(slice::from_raw_parts(output.data, output.length).to_vec());
        }
        assert_eq!(frames, [b"ab".to_vec(), b"next".to_vec()]);
        assert_eq!(
            sc_udp_video_reassembler_next_frame_v1(owner, &mut view()),
            SC_NO_FRAME
        );
        assert_eq!(sc_udp_video_reassembler_free_v1(owner), SC_OK);
    }
}
