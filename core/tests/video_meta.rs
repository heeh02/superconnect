use std::mem::size_of;
use std::ptr;

use superconnect_core::{
    decode_video_meta, encode_video_meta, sc_video_meta_decode_v1, sc_video_meta_encode_v1,
    ScVideoMetaDecodeV1, ScVideoMetaV1, VideoFrameMeta, VideoMetaDecode, VideoMetaEncodeError,
    SC_API_VERSION_V1, SC_BUFFER_TOO_SMALL, SC_INVALID_ARGUMENT, SC_OK, SC_UNSUPPORTED_VERSION,
    SC_VIDEO_META_ABSENT, SC_VIDEO_META_MALFORMED, SC_VIDEO_META_VALID, VIDEO_META_V1_SIZE,
    VIDEO_META_V2_SIZE,
};

fn meta(version: u32) -> ScVideoMetaV1 {
    ScVideoMetaV1 {
        struct_size: size_of::<ScVideoMetaV1>() as u32,
        api_version: SC_API_VERSION_V1,
        wire_version: version,
        is_synthetic: 1,
        is_keyframe: 1,
        source_frame_id: 0x0102_0304,
        capture_time_ms: 0x0a0b_0c0d,
        access_unit_seq: 0x1112_1314,
        stream_epoch: 0xa1a2_a3a4_a5a6_a7a8,
        reserved: 0,
    }
}

fn decode_output() -> ScVideoMetaDecodeV1 {
    ScVideoMetaDecodeV1 {
        struct_size: size_of::<ScVideoMetaDecodeV1>() as u32,
        api_version: SC_API_VERSION_V1,
        result: 0,
        wire_version: 0,
        is_synthetic: 0,
        is_keyframe: 0,
        source_frame_id: 0,
        capture_time_ms: 0,
        access_unit_seq: 0,
        payload_offset: 0,
        stream_epoch: 0,
        reserved: 0,
    }
}

#[test]
fn safe_codec_matches_swift_v1_and_v2_literals_byte_for_byte() {
    let fields = VideoFrameMeta {
        is_synthetic: true,
        is_keyframe: true,
        source_frame_id: 0x0102_0304,
        capture_time_ms: 0x0a0b_0c0d,
        access_unit_seq: 0x1112_1314,
        stream_epoch: 0xa1a2_a3a4_a5a6_a7a8,
    };
    let v1 = [
        0x53, 0x4d, 0x01, 0x03, 0x04, 0x03, 0x02, 0x01, 0x0d, 0x0c, 0x0b, 0x0a, 0x14, 0x13, 0x12,
        0x11,
    ];
    let v2 = [
        0x53, 0x4d, 0x02, 0x03, 0xa8, 0xa7, 0xa6, 0xa5, 0xa4, 0xa3, 0xa2, 0xa1, 0x04, 0x03, 0x02,
        0x01, 0x0d, 0x0c, 0x0b, 0x0a, 0x14, 0x13, 0x12, 0x11,
    ];
    let mut output = [0xa5; VIDEO_META_V2_SIZE];
    assert_eq!(encode_video_meta(&fields, 1, &mut output), Ok(16));
    assert_eq!(&output[..16], &v1);
    assert_eq!(output[16], 0xa5);
    assert_eq!(encode_video_meta(&fields, 2, &mut output), Ok(24));
    assert_eq!(output, v2);
    assert_eq!(encode_video_meta(&fields, 99, &mut output), Ok(24));
    assert_eq!(output, v2, "Swift normalizes every wire version >= 2 to v2");
    assert_eq!(
        encode_video_meta(&fields, 1, &mut output[..15]),
        Err(VideoMetaEncodeError::BufferTooSmall)
    );
}

#[test]
fn safe_decode_distinguishes_absent_valid_and_malformed_without_downgrade() {
    for absent in [
        &[][..],
        &[0x53][..],
        &[0, 0, 0, 1, 0x67][..],
        &[0x53, 0x00][..],
    ] {
        assert_eq!(decode_video_meta(absent), VideoMetaDecode::Absent);
    }
    for malformed in [
        &[0x53, 0x4d][..],
        &[0x53, 0x4d, 0x99, 0][..],
        &[0x53, 0x4d, 0x01, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0][..],
        &[
            0x53, 0x4d, 0x02, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
        ][..],
    ] {
        assert_eq!(decode_video_meta(malformed), VideoMetaDecode::Malformed);
    }

    let bytes = [
        0x53, 0x4d, 0x01, 0xfc, 0x04, 0x03, 0x02, 0x01, 0x0d, 0x0c, 0x0b, 0x0a, 0x14, 0x13, 0x12,
        0x11, 0, 0, 0, 1, 0x67,
    ];
    assert_eq!(
        decode_video_meta(&bytes),
        VideoMetaDecode::Valid {
            wire_version: 1,
            fields: VideoFrameMeta {
                is_synthetic: false,
                is_keyframe: false,
                source_frame_id: 0x0102_0304,
                capture_time_ms: 0x0a0b_0c0d,
                access_unit_seq: 0x1112_1314,
                stream_epoch: 0,
            },
            rest: &[0, 0, 0, 1, 0x67],
        },
        "unknown flag bits are ignored exactly like Swift"
    );
}

#[test]
fn ffi_layout_is_fixed_width_and_encode_is_queryable() {
    assert_eq!(size_of::<ScVideoMetaV1>(), 48);
    assert_eq!(size_of::<ScVideoMetaDecodeV1>(), 56);

    for (version, expected) in [
        (
            1,
            vec![0x53, 0x4d, 1, 3, 4, 3, 2, 1, 13, 12, 11, 10, 20, 19, 18, 17],
        ),
        (
            2,
            vec![
                0x53, 0x4d, 2, 3, 168, 167, 166, 165, 164, 163, 162, 161, 4, 3, 2, 1, 13, 12, 11,
                10, 20, 19, 18, 17,
            ],
        ),
    ] {
        let input = meta(version);
        let mut needed = 0usize;
        assert_eq!(
            unsafe { sc_video_meta_encode_v1(&input, ptr::null_mut(), 0, &mut needed) },
            SC_BUFFER_TOO_SMALL
        );
        assert_eq!(needed, expected.len());
        let mut output = [0xa5; VIDEO_META_V2_SIZE + 1];
        assert_eq!(
            unsafe {
                sc_video_meta_encode_v1(&input, output.as_mut_ptr(), expected.len(), &mut needed)
            },
            SC_OK
        );
        assert_eq!(&output[..expected.len()], expected);
        assert_eq!(output[expected.len()], 0xa5);
    }
}

#[test]
fn ffi_decode_reports_three_states_and_payload_offset() {
    let cases: &[(&[u8], u32, u32)] = &[
        (&[0, 0, 0, 1], SC_VIDEO_META_ABSENT, 0),
        (&[0x53], SC_VIDEO_META_ABSENT, 0),
        (&[0x53, 0x4d], SC_VIDEO_META_MALFORMED, 0),
        (&[0x53, 0x4d, 9, 0], SC_VIDEO_META_MALFORMED, 0),
    ];
    for (bytes, result, offset) in cases {
        let mut output = decode_output();
        assert_eq!(
            unsafe { sc_video_meta_decode_v1(bytes.as_ptr(), bytes.len(), &mut output) },
            SC_OK
        );
        assert_eq!((output.result, output.payload_offset), (*result, *offset));
    }

    let bytes = [
        0x53, 0x4d, 2, 2, 0xa8, 0xa7, 0xa6, 0xa5, 0xa4, 0xa3, 0xa2, 0xa1, 4, 3, 2, 1, 0x14, 0x13,
        0x12, 0x11, 0x24, 0x23, 0x22, 0x21, 0, 0, 0, 1,
    ];
    let mut output = decode_output();
    assert_eq!(
        unsafe { sc_video_meta_decode_v1(bytes.as_ptr(), bytes.len(), &mut output) },
        SC_OK
    );
    assert_eq!(
        (output.result, output.wire_version),
        (SC_VIDEO_META_VALID, 2)
    );
    assert_eq!((output.is_synthetic, output.is_keyframe), (0, 1));
    assert_eq!(output.source_frame_id, 0x0102_0304);
    assert_eq!(output.capture_time_ms, 0x1112_1314);
    assert_eq!(output.access_unit_seq, 0x2122_2324);
    assert_eq!(output.stream_epoch, 0xa1a2_a3a4_a5a6_a7a8);
    assert_eq!(output.payload_offset, 24);
}

#[test]
fn ffi_rejects_invalid_struct_fields_versions_and_sizes() {
    let mut needed = 0usize;
    for invalid in [
        ScVideoMetaV1 {
            wire_version: 0,
            ..meta(1)
        },
        ScVideoMetaV1 {
            wire_version: 3,
            ..meta(1)
        },
        ScVideoMetaV1 {
            is_synthetic: 2,
            ..meta(1)
        },
        ScVideoMetaV1 {
            is_keyframe: 2,
            ..meta(1)
        },
        ScVideoMetaV1 {
            reserved: 1,
            ..meta(1)
        },
        ScVideoMetaV1 {
            struct_size: 47,
            ..meta(1)
        },
    ] {
        assert_eq!(
            unsafe { sc_video_meta_encode_v1(&invalid, ptr::null_mut(), 0, &mut needed) },
            SC_INVALID_ARGUMENT
        );
    }
    let wrong_version = ScVideoMetaV1 {
        api_version: 2,
        ..meta(1)
    };
    assert_eq!(
        unsafe { sc_video_meta_encode_v1(&wrong_version, ptr::null_mut(), 0, &mut needed) },
        SC_UNSUPPORTED_VERSION
    );

    let bytes = [0u8; 1];
    let mut short = decode_output();
    short.struct_size = 55;
    assert_eq!(
        unsafe { sc_video_meta_decode_v1(bytes.as_ptr(), bytes.len(), &mut short) },
        SC_INVALID_ARGUMENT
    );
    let mut wrong = decode_output();
    wrong.api_version = 2;
    assert_eq!(
        unsafe { sc_video_meta_decode_v1(bytes.as_ptr(), bytes.len(), &mut wrong) },
        SC_UNSUPPORTED_VERSION
    );
}

#[repr(C)]
struct OversizedDecode {
    known: ScVideoMetaDecodeV1,
    future: u64,
}

#[test]
fn ffi_accepts_known_prefix_extensions_and_preserves_future_output() {
    #[repr(C)]
    struct OversizedMeta {
        known: ScVideoMetaV1,
        future: u64,
    }
    let input = OversizedMeta {
        known: ScVideoMetaV1 {
            struct_size: size_of::<OversizedMeta>() as u32,
            ..meta(1)
        },
        future: 0x1122_3344_5566_7788,
    };
    let mut bytes = [0u8; VIDEO_META_V1_SIZE];
    let mut needed = 0usize;
    assert_eq!(
        unsafe {
            sc_video_meta_encode_v1(&input.known, bytes.as_mut_ptr(), bytes.len(), &mut needed)
        },
        SC_OK
    );
    assert_eq!(input.future, 0x1122_3344_5566_7788);

    let mut output = OversizedDecode {
        known: ScVideoMetaDecodeV1 {
            struct_size: size_of::<OversizedDecode>() as u32,
            ..decode_output()
        },
        future: 0xa5a5_a5a5_a5a5_a5a5,
    };
    assert_eq!(
        unsafe { sc_video_meta_decode_v1(bytes.as_ptr(), bytes.len(), &mut output.known) },
        SC_OK
    );
    assert_eq!(
        output.known.struct_size,
        size_of::<OversizedDecode>() as u32
    );
    assert_eq!(output.future, 0xa5a5_a5a5_a5a5_a5a5);
}

#[test]
fn ffi_null_alignment_wrapping_and_aliases_fail_before_access() {
    let input = meta(1);
    let mut needed = 0usize;
    assert_eq!(
        unsafe { sc_video_meta_encode_v1(ptr::null(), ptr::null_mut(), 0, &mut needed) },
        SC_INVALID_ARGUMENT
    );
    assert_eq!(
        unsafe { sc_video_meta_encode_v1(&input, ptr::null_mut(), 16, &mut needed) },
        SC_INVALID_ARGUMENT
    );
    assert_eq!(
        unsafe { sc_video_meta_encode_v1(&input, ptr::null_mut(), 0, ptr::null_mut()) },
        SC_INVALID_ARGUMENT
    );
    assert_eq!(
        unsafe {
            sc_video_meta_encode_v1(
                &input,
                ptr::without_provenance_mut(usize::MAX - 7),
                16,
                &mut needed,
            )
        },
        SC_INVALID_ARGUMENT
    );

    let mut storage = [0u64; 8];
    let input_ptr = storage.as_mut_ptr().cast::<ScVideoMetaV1>();
    unsafe { input_ptr.write(input) };
    assert_eq!(
        unsafe { sc_video_meta_encode_v1(input_ptr, input_ptr.cast::<u8>(), 16, &mut needed,) },
        SC_INVALID_ARGUMENT
    );
    assert_eq!(
        unsafe {
            sc_video_meta_encode_v1(input_ptr, ptr::null_mut(), 0, input_ptr.cast::<usize>())
        },
        SC_INVALID_ARGUMENT
    );

    let mut output = decode_output();
    assert_eq!(
        unsafe { sc_video_meta_decode_v1(ptr::null(), 0, &mut output) },
        SC_OK
    );
    assert_eq!(output.result, SC_VIDEO_META_ABSENT);
    assert_eq!(
        unsafe { sc_video_meta_decode_v1(ptr::null(), 1, &mut output) },
        SC_INVALID_ARGUMENT
    );
    assert_eq!(
        unsafe { sc_video_meta_decode_v1(ptr::without_provenance(usize::MAX - 1), 8, &mut output) },
        SC_INVALID_ARGUMENT
    );
    assert_eq!(
        unsafe {
            sc_video_meta_decode_v1(
                (&mut output as *mut ScVideoMetaDecodeV1).cast(),
                16,
                &mut output,
            )
        },
        SC_INVALID_ARGUMENT
    );
    let misaligned = unsafe { storage.as_mut_ptr().cast::<u8>().add(1) };
    assert_eq!(
        unsafe {
            sc_video_meta_decode_v1(ptr::null(), 0, misaligned.cast::<ScVideoMetaDecodeV1>())
        },
        SC_INVALID_ARGUMENT
    );
}
