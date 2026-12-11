use superconnect_core::udp_video::{
    encode_probe, packetize, parse_packet, parse_probe, Frame, Reassembler, ReassemblyOutput as Out,
};

fn packets(bytes: &[u8], seq: u32, epoch: u32, cap: usize) -> Vec<Vec<u8>> {
    packetize(&[], bytes, seq, epoch, false, cap).unwrap()
}

fn active(epoch: u32, seq: u32) -> Reassembler {
    let mut owner = Reassembler::default();
    owner.prepare_epoch(epoch, Some(seq));
    assert_eq!(owner.activate_pending_epoch(), Some(vec![]));
    owner
}

fn frame(bytes: &[u8]) -> Out {
    Out::Frame(Frame {
        bytes: bytes.to_vec(),
        is_keyframe: false,
    })
}

fn unhex(value: &str) -> Vec<u8> {
    value
        .as_bytes()
        .chunks_exact(2)
        .map(|part| u8::from_str_radix(std::str::from_utf8(part).unwrap(), 16).unwrap())
        .collect()
}

#[test]
fn existing_private_wire_vectors_are_unchanged() {
    let document: serde_json::Value =
        serde_json::from_str(include_str!("../../proto/vectors-private.json")).unwrap();
    for vector in document["udpVideoVectors"].as_array().unwrap() {
        let bytes = unhex(vector["frameHex"].as_str().unwrap());
        let actual = packetize(
            &[],
            &bytes,
            vector["frameSeq"].as_u64().unwrap() as u32,
            vector["gopEpoch"].as_u64().unwrap() as u32,
            vector["keyframe"].as_bool().unwrap(),
            vector["maxPayload"].as_u64().unwrap() as usize,
        )
        .unwrap();
        let expected: Vec<_> = vector["packetsHex"]
            .as_array()
            .unwrap()
            .iter()
            .map(|hex| unhex(hex.as_str().unwrap()))
            .collect();
        assert_eq!(actual, expected, "{}", vector["name"]);
    }
}

#[test]
fn virtual_prefix_and_probe_keep_the_existing_bytes() {
    assert_eq!(
        packetize(&[1, 2, 3], &[4, 5], 7, 9, false, 2).unwrap(),
        packets(&[1, 2, 3, 4, 5], 7, 9, 2)
    );
    assert_eq!(packets(&[1, 2], 0, 0, 0).len(), 2);
    let probe = encode_probe(0x1234_5678);
    assert_eq!(probe, *b"SP\x01\x78\x56\x34\x12");
    assert_eq!(parse_probe(&probe), Some(0x1234_5678));
    assert_eq!(parse_packet(&probe), None);
    assert_eq!(parse_probe(&probe[..6]), None);
}

#[test]
fn malformed_headers_and_unrepresentable_fragment_counts_are_rejected() {
    let mut packet = packets(b"a", 0, 0, 1).remove(0);
    packet[1] = 0x80; // Existing decoders ignore non-keyframe flag bits.
    assert!(!parse_packet(&packet).unwrap().0.is_keyframe);
    packet[4] = 0;
    assert!(parse_packet(&packet).is_none());
    assert!(packetize(&[], &vec![0; 65536], 0, 0, false, 1).is_err());
    assert!(packetize(&[], &vec![0; 65536], 0, 0, false, 65536).is_err());
}

#[test]
fn early_udp_waits_for_the_reliable_epoch_and_decoder_barrier() {
    let mut owner = Reassembler::default();
    let packet = packets(b"early", 20, 7, 1200).remove(0);
    assert_eq!(owner.ingest(&packet), Out::Stale);
    assert!(!owner.needs_keyframe());
    owner.prepare_epoch(7, Some(20));
    assert!(!owner.should_request_keyframe());
    assert_eq!(
        owner.activate_pending_epoch(),
        Some(vec![Frame {
            bytes: b"early".to_vec(),
            is_keyframe: false,
        }])
    );
    assert_eq!(owner.ingest(&packet), Out::Stale);
}

#[test]
fn next_frame_may_complete_before_the_current_tail_without_loss() {
    let mut owner = active(1, 10);
    let ten = packets(b"ab", 10, 1, 1);
    assert_eq!(owner.ingest(&ten[0]), Out::Incomplete);
    assert_eq!(
        owner.ingest(&packets(b"next", 11, 1, 1200)[0]),
        Out::Incomplete
    );
    assert!(!owner.needs_keyframe());
    assert_eq!(owner.ingest(&ten[1]), frame(b"ab"));
    // Preserve the adapters' one-output-per-ingest contract, including the queued N+1.
    assert_eq!(
        owner.ingest(&packets(b"later", 12, 1, 1200)[0]),
        frame(b"next")
    );
    assert!(!owner.needs_keyframe());
}

#[test]
fn missing_dependency_requests_one_reliable_keyframe_and_blocks_p_frames() {
    let mut owner = active(1, 0);
    assert_eq!(owner.ingest(&packets(b"ab", 0, 1, 1)[0]), Out::Incomplete);
    assert_eq!(owner.ingest(&packets(b"c", 1, 1, 1)[0]), Out::Incomplete);
    assert_eq!(owner.ingest(&packets(b"d", 2, 1, 1)[0]), Out::Stale);
    assert!(owner.should_request_keyframe());
    owner.prepare_epoch(2, Some(100));
    assert!(!owner.should_request_keyframe());
    assert_eq!(
        owner.ingest(&packets(b"new", 100, 2, 1200)[0]),
        Out::Incomplete
    );
    assert_eq!(owner.activate_pending_epoch().unwrap()[0].bytes, b"new");
}

#[test]
fn duplicate_bytes_are_idempotent_and_conflicts_invalidate_the_chain() {
    let mut owner = active(1, 0);
    let packets = packets(b"ab", 0, 1, 1);
    assert_eq!(owner.ingest(&packets[0]), Out::Incomplete);
    assert_eq!(owner.ingest(&packets[0]), Out::Incomplete);
    let mut conflict = packets[0].clone();
    *conflict.last_mut().unwrap() ^= 1;
    assert_eq!(owner.ingest(&conflict), Out::Malformed);
    assert!(owner.should_request_keyframe());
    assert_eq!(owner.ingest(&packets[1]), Out::Stale);
}

#[test]
fn pending_frame_limit_defers_the_loss_request_until_activation() {
    let mut owner = Reassembler::default();
    owner.prepare_epoch(1, Some(0));
    for seq in 0..5 {
        assert_eq!(owner.ingest(&packets(b"p", seq, 1, 1)[0]), Out::Incomplete);
    }
    assert!(owner.needs_keyframe());
    assert!(!owner.should_request_keyframe());
    assert_eq!(owner.activate_pending_epoch(), Some(vec![]));
    assert!(owner.should_request_keyframe());
}

#[test]
fn sequence_wrap_and_session_reset_do_not_reuse_old_delivery_state() {
    let mut owner = active(1, u32::MAX);
    assert_eq!(owner.ingest(&packets(b"a", u32::MAX, 1, 1)[0]), frame(b"a"));
    assert_eq!(owner.ingest(&packets(b"b", 0, 1, 1)[0]), frame(b"b"));
    owner.reset();
    assert_eq!(owner.ingest(&packets(b"c", 0, 1, 1)[0]), Out::Stale);
    assert!(!owner.needs_keyframe());
    owner.prepare_epoch(1, Some(0));
    assert_eq!(owner.activate_pending_epoch().unwrap()[0].bytes, b"c");
}
