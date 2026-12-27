use std::mem::size_of;
use std::ptr;

use superconnect_core::{
    encode_frame, sc_frame_decoder_consume_v1, sc_frame_decoder_free_v1, sc_frame_decoder_new_v1,
    sc_frame_decoder_next_v1, sc_frame_decoder_push_v1, sc_frame_decoder_reset_v1,
    sc_frame_encode_header_v1, sc_frame_encode_v1, sc_input_decode_v1, sc_input_encode_v1,
    sc_input_is_replaceable_v1, sc_input_sequenced_decode_v1, sc_input_sequenced_encode_v1,
    FrameDecoder, FrameError, ScFrameDecoderConfigV1, ScFrameDecoderV1, ScFrameV1, ScFrameViewV1,
    ScInputEventV1, SC_API_VERSION_V1, SC_BUFFER_TOO_SMALL, SC_DECODER_POISONED,
    SC_FRAME_TOO_LARGE, SC_INPUT_RECORD_V1_SIZE, SC_INPUT_SEQUENCED_RECORD_V1_SIZE,
    SC_INVALID_ARGUMENT, SC_NO_FRAME, SC_OK, SC_STALE_VIEW, SC_UNSUPPORTED_VERSION,
};

const MAX_PAYLOAD: usize = 16 * 1024 * 1024;
const MAX_BUFFERED: usize = MAX_PAYLOAD + 6;

fn config() -> ScFrameDecoderConfigV1 {
    ScFrameDecoderConfigV1 {
        struct_size: size_of::<ScFrameDecoderConfigV1>() as u32,
        api_version: SC_API_VERSION_V1,
        max_buffered_bytes: 0,
    }
}

fn decoder() -> *mut ScFrameDecoderV1 {
    let mut decoder = ptr::null_mut();
    assert_eq!(
        unsafe { sc_frame_decoder_new_v1(&config(), &mut decoder) },
        SC_OK
    );
    decoder
}

fn view() -> ScFrameViewV1 {
    ScFrameViewV1 {
        struct_size: size_of::<ScFrameViewV1>() as u32,
        api_version: SC_API_VERSION_V1,
        channel: 0,
        flags: 0,
        reserved: 0,
        payload: ptr::null(),
        payload_length: 0,
        generation: 0,
    }
}

fn input_event() -> ScInputEventV1 {
    ScInputEventV1 {
        struct_size: size_of::<ScInputEventV1>() as u32,
        api_version: SC_API_VERSION_V1,
        event_type: 7,
        tool: 3,
        buttons: 0xa5,
        flags: 0x5a,
        reserved: 0,
        timestamp_ms: 0x0807_0605_0403_0201,
        x: f32::from_bits(0x3f01_0203),
        y: f32::from_bits(0xbf04_0506),
        pressure: f32::from_bits(0x3e07_0809),
        tilt_x: f32::from_bits(0x410a_0b0c),
        tilt_y: f32::from_bits(0xc10d_0e0f),
        scroll_x: f32::from_bits(0x4010_1112),
        scroll_y: f32::from_bits(0xc013_1415),
        key_code: 0x1617,
        pointer_id: 0x1819,
    }
}

#[test]
fn input_replaceability_v1_matches_the_complete_legal_policy_matrix() {
    for event_type in 0..=7 {
        for tool in 0..=3 {
            for buttons in 0..=u8::MAX {
                let event = ScInputEventV1 {
                    event_type,
                    tool,
                    buttons,
                    reserved: u32::MAX,
                    ..input_event()
                };
                let mut replaceable = 0xa5;
                assert_eq!(
                    unsafe { sc_input_is_replaceable_v1(&event, &mut replaceable) },
                    SC_OK,
                    "type={event_type} tool={tool} buttons={buttons}"
                );
                let expected = u8::from(matches!(event_type, 1 | 3) && buttons == 0);
                assert_eq!(
                    replaceable, expected,
                    "type={event_type} tool={tool} buttons={buttons}"
                );
            }
        }
    }
}

#[test]
fn input_replaceability_v1_rejects_invalid_inputs_without_writing_output() {
    let mut output = 0xa5;
    assert_eq!(
        unsafe { sc_input_is_replaceable_v1(ptr::null(), &mut output) },
        SC_INVALID_ARGUMENT
    );
    assert_eq!(output, 0xa5);

    let event = input_event();
    assert_eq!(
        unsafe { sc_input_is_replaceable_v1(&event, ptr::null_mut()) },
        SC_INVALID_ARGUMENT
    );

    let short = VersionPrefix {
        struct_size: size_of::<VersionPrefix>() as u32,
        api_version: SC_API_VERSION_V1,
    };
    assert_eq!(
        unsafe {
            sc_input_is_replaceable_v1(
                (&short as *const VersionPrefix).cast::<ScInputEventV1>(),
                &mut output,
            )
        },
        SC_INVALID_ARGUMENT
    );
    assert_eq!(output, 0xa5);

    let mut wrong_version = input_event();
    wrong_version.api_version = SC_API_VERSION_V1 + 1;
    assert_eq!(
        unsafe { sc_input_is_replaceable_v1(&wrong_version, &mut output) },
        SC_UNSUPPORTED_VERSION
    );
    assert_eq!(output, 0xa5);

    let misaligned_storage = [0u64; 8];
    let misaligned = unsafe {
        misaligned_storage
            .as_ptr()
            .cast::<u8>()
            .add(1)
            .cast::<ScInputEventV1>()
    };
    assert_eq!(
        unsafe { sc_input_is_replaceable_v1(misaligned, &mut output) },
        SC_INVALID_ARGUMENT
    );
    assert_eq!(output, 0xa5);

    let mut invalid_type = input_event();
    invalid_type.event_type = 8;
    assert_eq!(
        unsafe { sc_input_is_replaceable_v1(&invalid_type, &mut output) },
        SC_INVALID_ARGUMENT
    );
    assert_eq!(output, 0xa5);

    let mut invalid_tool = input_event();
    invalid_tool.tool = 4;
    assert_eq!(
        unsafe { sc_input_is_replaceable_v1(&invalid_tool, &mut output) },
        SC_INVALID_ARGUMENT
    );
    assert_eq!(output, 0xa5);

    let mut aliased = ScInputEventV1 {
        event_type: 3,
        buttons: 0,
        ..input_event()
    };
    let aliased_event = &mut aliased as *mut ScInputEventV1;
    let aliased_output = unsafe { aliased_event.cast::<u8>().add(8) };
    assert_eq!(
        unsafe { sc_input_is_replaceable_v1(aliased_event, aliased_output) },
        SC_INVALID_ARGUMENT
    );
    assert_eq!(aliased.event_type, 3);
}

#[test]
fn header_only_encode_is_exact_queryable_and_matches_full_prefix() {
    let mut short = [0xa5u8; 6];
    let mut short_needed = 0usize;
    assert_eq!(
        unsafe { sc_frame_encode_header_v1(3, 4, 1, short.as_mut_ptr(), 5, &mut short_needed,) },
        SC_BUFFER_TOO_SMALL
    );
    assert_eq!(short_needed, 6);
    assert_eq!(short, [0xa5; 6]);

    let cases = [
        (0usize, [3, 4, 0, 0, 0, 0]),
        (1usize, [3, 4, 1, 0, 0, 0]),
        (MAX_PAYLOAD, [3, 4, 0, 0, 0, 1]),
    ];
    for (length, expected) in cases {
        let mut needed = 0usize;
        assert_eq!(
            unsafe { sc_frame_encode_header_v1(3, 4, length, ptr::null_mut(), 0, &mut needed) },
            SC_BUFFER_TOO_SMALL
        );
        assert_eq!(needed, 6);

        let mut output = [0xa5u8; 7];
        assert_eq!(
            unsafe { sc_frame_encode_header_v1(3, 4, length, output.as_mut_ptr(), 6, &mut needed) },
            SC_OK
        );
        assert_eq!(&output[..6], &expected);
        assert_eq!(output[6], 0xa5);
    }

    for payload in [&[][..], &[0xcc][..]] {
        let frame = ScFrameV1 {
            struct_size: size_of::<ScFrameV1>() as u32,
            api_version: SC_API_VERSION_V1,
            channel: 3,
            flags: 4,
            reserved: 0,
            payload: payload.as_ptr(),
            payload_length: payload.len(),
        };
        let mut full = [0u8; 7];
        let mut header = [0u8; 6];
        let mut needed = 0usize;
        assert_eq!(
            unsafe { sc_frame_encode_v1(&frame, full.as_mut_ptr(), full.len(), &mut needed) },
            SC_OK
        );
        assert_eq!(
            unsafe {
                sc_frame_encode_header_v1(
                    3,
                    4,
                    payload.len(),
                    header.as_mut_ptr(),
                    header.len(),
                    &mut needed,
                )
            },
            SC_OK
        );
        assert_eq!(&full[..6], &header);
    }
}

#[test]
fn header_only_encode_rejects_oversize_before_narrowing_or_pointer_use() {
    assert_eq!(
        unsafe {
            sc_frame_encode_header_v1(
                1,
                2,
                MAX_PAYLOAD + 1,
                ptr::without_provenance_mut(usize::MAX - 2),
                usize::MAX,
                ptr::null_mut(),
            )
        },
        SC_FRAME_TOO_LARGE
    );

    let mut storage = [0u64; 2];
    assert_eq!(
        unsafe {
            sc_frame_encode_header_v1(
                1,
                2,
                1,
                storage.as_mut_ptr().cast(),
                6,
                storage.as_mut_ptr().cast(),
            )
        },
        SC_INVALID_ARGUMENT
    );
    let mut needed = 0usize;
    assert_eq!(
        unsafe { sc_frame_encode_header_v1(1, 2, 1, ptr::null_mut(), 0, ptr::null_mut()) },
        SC_INVALID_ARGUMENT
    );
    assert_eq!(
        unsafe { sc_frame_encode_header_v1(1, 2, 1, ptr::null_mut(), 6, &mut needed) },
        SC_INVALID_ARGUMENT
    );
    assert_eq!(
        unsafe {
            sc_frame_encode_header_v1(
                1,
                2,
                1,
                ptr::without_provenance_mut(usize::MAX - 2),
                6,
                &mut needed,
            )
        },
        SC_INVALID_ARGUMENT
    );
}

#[test]
fn decoder_streaming_matrix_preserves_boundaries_and_order() {
    let mut decoder = FrameDecoder::new(MAX_BUFFERED);
    let bytes = [1u8, 2, 0, 0, 0, 0, 3, 4, 1, 0, 0, 0, 0xaa];
    for byte in bytes {
        decoder.push(&[byte]).unwrap();
        while let Some(meta) = decoder.peek().unwrap() {
            if meta.payload_length == 0 {
                assert_eq!((meta.channel, meta.flags), (1, 2));
            } else {
                assert_eq!((meta.channel, meta.flags, meta.payload_length), (3, 4, 1));
            }
            decoder.consume(meta.generation).unwrap();
        }
    }

    let mut split = FrameDecoder::new(MAX_BUFFERED);
    split.push(&[5, 6, 1, 0, 0]).unwrap();
    assert_eq!(split.peek(), Ok(None));
    split.push(&[0]).unwrap();
    assert_eq!(split.peek(), Ok(None));
    split.push(&[0xbb]).unwrap();
    let meta = split.peek().unwrap().unwrap();
    assert_eq!((meta.channel, meta.flags, meta.payload_length), (5, 6, 1));

    let mut coalesced = FrameDecoder::new(MAX_BUFFERED);
    coalesced.push(&bytes).unwrap();
    let first = coalesced.peek().unwrap().unwrap();
    assert_eq!(
        (first.channel, first.flags, first.payload_length),
        (1, 2, 0)
    );
    coalesced.consume(first.generation).unwrap();
    let second = coalesced.peek().unwrap().unwrap();
    assert_eq!(
        (second.channel, second.flags, second.payload_length),
        (3, 4, 1)
    );

    let mut boundary = FrameDecoder::new(usize::MAX);
    let mut maximum = vec![0u8; MAX_BUFFERED];
    maximum[..6].copy_from_slice(&[7, 8, 0, 0, 0, 1]);
    boundary.push(&maximum[..6]).unwrap();
    assert_eq!(boundary.peek(), Ok(None));
    boundary.push(&maximum[6..]).unwrap();
    assert_eq!(
        boundary.peek().unwrap().unwrap().payload_length,
        MAX_PAYLOAD
    );
}

#[test]
fn decoder_oversize_poison_requires_explicit_reset_and_invalidates_views() {
    let mut decoder = FrameDecoder::new(MAX_BUFFERED);
    decoder.push(&[9, 10, 0, 0, 0, 0]).unwrap();
    let old_generation = decoder.peek().unwrap().unwrap().generation;
    let oversized_buffer = vec![0u8; MAX_BUFFERED + 1];
    assert_eq!(decoder.push(&oversized_buffer), Err(FrameError::TooLarge));
    assert_eq!(decoder.peek(), Err(FrameError::Poisoned));
    assert_eq!(decoder.consume(old_generation), Err(FrameError::Poisoned));
    decoder.reset();
    assert_eq!(decoder.consume(old_generation), Err(FrameError::StaleView));
    decoder.push(&[1, 2, 0, 0, 0, 0]).unwrap();
    assert!(decoder.peek().unwrap().is_some());

    let declared_oversize = [1u8, 2, 1, 0, 0, 1];
    decoder.reset();
    decoder.push(&declared_oversize).unwrap();
    assert_eq!(decoder.peek(), Err(FrameError::TooLarge));
    assert_eq!(decoder.push(&[]), Err(FrameError::Poisoned));
}

#[test]
fn ffi_decoder_reports_stable_poison_status_until_reset() {
    let decoder = decoder();
    let declared_oversize = [1u8, 2, 1, 0, 0, 1];
    assert_eq!(
        unsafe {
            sc_frame_decoder_push_v1(decoder, declared_oversize.as_ptr(), declared_oversize.len())
        },
        SC_OK
    );
    assert_eq!(
        unsafe { sc_frame_decoder_next_v1(decoder, &mut view()) },
        SC_FRAME_TOO_LARGE
    );
    assert_eq!(
        unsafe { sc_frame_decoder_push_v1(decoder, ptr::null(), 0) },
        SC_DECODER_POISONED
    );
    assert_eq!(
        unsafe { sc_frame_decoder_next_v1(decoder, &mut view()) },
        SC_DECODER_POISONED
    );
    assert_eq!(
        unsafe { sc_frame_decoder_consume_v1(decoder, 1) },
        SC_DECODER_POISONED
    );
    assert_eq!(
        unsafe { sc_frame_decoder_next_v1(decoder, ptr::null_mut()) },
        SC_DECODER_POISONED
    );
    assert_eq!(
        unsafe { sc_frame_decoder_push_v1(decoder, ptr::null(), 1) },
        SC_DECODER_POISONED
    );
    assert_eq!(unsafe { sc_frame_decoder_reset_v1(decoder) }, SC_OK);
    assert_eq!(
        unsafe { sc_frame_decoder_next_v1(decoder, &mut view()) },
        SC_NO_FRAME
    );

    let valid = [5u8, 6, 0, 0, 0, 0];
    assert_eq!(
        unsafe { sc_frame_decoder_push_v1(decoder, valid.as_ptr(), valid.len()) },
        SC_OK
    );
    let mut borrowed = view();
    assert_eq!(
        unsafe { sc_frame_decoder_next_v1(decoder, &mut borrowed) },
        SC_OK
    );
    assert_eq!(
        unsafe { sc_frame_decoder_push_v1(decoder, ptr::null(), MAX_BUFFERED + 1) },
        SC_FRAME_TOO_LARGE
    );
    assert_eq!(
        unsafe { sc_frame_decoder_consume_v1(decoder, borrowed.generation) },
        SC_DECODER_POISONED
    );
    assert_eq!(unsafe { sc_frame_decoder_reset_v1(decoder) }, SC_OK);
    assert_eq!(
        unsafe { sc_frame_decoder_consume_v1(decoder, borrowed.generation) },
        SC_STALE_VIEW
    );
    assert_eq!(unsafe { sc_frame_decoder_free_v1(decoder) }, SC_OK);
}

#[repr(C)]
struct OversizedInputEvent {
    known: ScInputEventV1,
    future: u64,
}

#[repr(C, align(8))]
struct VersionPrefix {
    struct_size: u32,
    api_version: u32,
}

#[test]
fn input_v1_round_trip_is_strict_and_bit_exact() {
    let expected = [
        7, 3, 0xa5, 0x5a, 1, 2, 3, 4, 5, 6, 7, 8, 3, 2, 1, 0x3f, 6, 5, 4, 0xbf, 9, 8, 7, 0x3e, 12,
        11, 10, 0x41, 15, 14, 13, 0xc1, 18, 17, 16, 0x40, 21, 20, 19, 0xc0, 0x17, 0x16, 0x19, 0x18,
    ];
    let event = input_event();
    let mut needed = 0usize;
    assert_eq!(
        unsafe { sc_input_encode_v1(&event, ptr::null_mut(), 0, &mut needed) },
        SC_BUFFER_TOO_SMALL
    );
    assert_eq!(needed, 44);
    let mut encoded = [0u8; 44];
    assert_eq!(
        unsafe { sc_input_encode_v1(&event, encoded.as_mut_ptr(), encoded.len(), &mut needed,) },
        SC_OK
    );
    assert_eq!(encoded, expected);

    let mut decoded = ScInputEventV1 {
        event_type: 0,
        tool: 0,
        ..event
    };
    assert_eq!(
        unsafe { sc_input_decode_v1(encoded.as_ptr(), encoded.len(), &mut decoded) },
        SC_OK
    );
    assert_eq!(decoded.event_type, 7);
    assert_eq!(decoded.tool, 3);
    assert_eq!(decoded.timestamp_ms, 0x0807_0605_0403_0201);
    assert_eq!(decoded.x.to_bits(), 0x3f01_0203);
    assert_eq!(decoded.scroll_y.to_bits(), 0xc013_1415);
    assert_eq!((decoded.key_code, decoded.pointer_id), (0x1617, 0x1819));

    let sequence = 0x0001_0203_0405_0607_u64;
    let mut sequenced = [0u8; SC_INPUT_SEQUENCED_RECORD_V1_SIZE];
    assert_eq!(SC_INPUT_RECORD_V1_SIZE, expected.len());
    needed = 0;
    assert_eq!(
        unsafe { sc_input_sequenced_encode_v1(&event, sequence, ptr::null_mut(), 0, &mut needed) },
        SC_BUFFER_TOO_SMALL
    );
    assert_eq!(needed, SC_INPUT_SEQUENCED_RECORD_V1_SIZE);
    assert_eq!(
        unsafe {
            sc_input_sequenced_encode_v1(
                &event,
                sequence,
                sequenced.as_mut_ptr(),
                sequenced.len(),
                &mut needed,
            )
        },
        SC_OK
    );
    assert_eq!(needed, SC_INPUT_SEQUENCED_RECORD_V1_SIZE);
    assert_eq!(&sequenced[..SC_INPUT_RECORD_V1_SIZE], &expected);
    assert_eq!(
        &sequenced[SC_INPUT_RECORD_V1_SIZE..],
        &sequence.to_le_bytes()
    );

    decoded.event_type = 0;
    let mut decoded_sequence = 0;
    assert_eq!(
        unsafe {
            sc_input_sequenced_decode_v1(
                sequenced.as_ptr(),
                sequenced.len(),
                &mut decoded,
                &mut decoded_sequence,
            )
        },
        SC_OK
    );
    assert_eq!(decoded.event_type, 7);
    assert_eq!(decoded_sequence, sequence);
}

#[test]
fn input_v1_rejects_wrong_lengths_and_invalid_enum_boundaries() {
    let mut event = input_event();
    let mut bytes = [0u8; 45];
    let mut needed = 0usize;
    assert_eq!(
        unsafe { sc_input_encode_v1(&event, bytes.as_mut_ptr(), 44, &mut needed) },
        SC_OK
    );
    let mut output = input_event();
    assert_eq!(
        unsafe { sc_input_decode_v1(bytes.as_ptr(), 43, &mut output) },
        SC_INVALID_ARGUMENT
    );
    assert_eq!(
        unsafe { sc_input_decode_v1(bytes.as_ptr(), 44, &mut output) },
        SC_OK
    );
    assert_eq!(
        unsafe { sc_input_decode_v1(bytes.as_ptr(), 45, &mut output) },
        SC_INVALID_ARGUMENT
    );

    event.event_type = 8;
    assert_eq!(
        unsafe { sc_input_encode_v1(&event, ptr::null_mut(), 0, &mut needed) },
        SC_INVALID_ARGUMENT
    );
    event.event_type = 7;
    event.tool = 4;
    assert_eq!(
        unsafe { sc_input_encode_v1(&event, ptr::null_mut(), 0, &mut needed) },
        SC_INVALID_ARGUMENT
    );

    bytes[0] = 8;
    bytes[1] = 3;
    assert_eq!(
        unsafe { sc_input_decode_v1(bytes.as_ptr(), 44, &mut output) },
        SC_INVALID_ARGUMENT
    );
    bytes[0] = 7;
    bytes[1] = 4;
    assert_eq!(
        unsafe { sc_input_decode_v1(bytes.as_ptr(), 44, &mut output) },
        SC_INVALID_ARGUMENT
    );

    event = input_event();
    let mut sequenced = [0xa5u8; SC_INPUT_SEQUENCED_RECORD_V1_SIZE + 1];
    assert_eq!(
        unsafe {
            sc_input_sequenced_encode_v1(
                &event,
                0,
                sequenced.as_mut_ptr(),
                SC_INPUT_SEQUENCED_RECORD_V1_SIZE,
                &mut needed,
            )
        },
        SC_INVALID_ARGUMENT
    );
    assert_eq!(sequenced, [0xa5; SC_INPUT_SEQUENCED_RECORD_V1_SIZE + 1]);
    assert_eq!(
        unsafe {
            sc_input_sequenced_encode_v1(
                &event,
                7,
                sequenced.as_mut_ptr(),
                SC_INPUT_SEQUENCED_RECORD_V1_SIZE,
                &mut needed,
            )
        },
        SC_OK
    );
    assert_eq!(sequenced[SC_INPUT_SEQUENCED_RECORD_V1_SIZE], 0xa5);
    let mut sequence = 0xa5a5_a5a5_a5a5_a5a5;
    output.event_type = 0xa5;
    assert_eq!(
        unsafe {
            sc_input_sequenced_decode_v1(
                sequenced.as_ptr(),
                SC_INPUT_SEQUENCED_RECORD_V1_SIZE - 1,
                &mut output,
                &mut sequence,
            )
        },
        SC_INVALID_ARGUMENT
    );
    assert_eq!(sequence, 0xa5a5_a5a5_a5a5_a5a5);
    assert_eq!(output.event_type, 0xa5);
    assert_eq!(
        unsafe {
            sc_input_sequenced_decode_v1(
                sequenced.as_ptr(),
                SC_INPUT_RECORD_V1_SIZE,
                &mut output,
                &mut sequence,
            )
        },
        SC_INVALID_ARGUMENT
    );
    sequenced[SC_INPUT_RECORD_V1_SIZE..SC_INPUT_SEQUENCED_RECORD_V1_SIZE].fill(0);
    assert_eq!(
        unsafe {
            sc_input_sequenced_decode_v1(
                sequenced.as_ptr(),
                SC_INPUT_SEQUENCED_RECORD_V1_SIZE,
                &mut output,
                &mut sequence,
            )
        },
        SC_INVALID_ARGUMENT
    );
    assert_eq!(sequence, 0xa5a5_a5a5_a5a5_a5a5);
    assert_eq!(output.event_type, 0xa5);

    assert_eq!(
        unsafe {
            sc_input_sequenced_encode_v1(
                &event,
                7,
                sequenced.as_mut_ptr(),
                SC_INPUT_SEQUENCED_RECORD_V1_SIZE,
                &mut needed,
            )
        },
        SC_OK
    );
    sequenced[0] = 8;
    assert_eq!(
        unsafe {
            sc_input_sequenced_decode_v1(
                sequenced.as_ptr(),
                SC_INPUT_SEQUENCED_RECORD_V1_SIZE,
                &mut output,
                &mut sequence,
            )
        },
        SC_INVALID_ARGUMENT
    );
    assert_eq!(sequence, 0xa5a5_a5a5_a5a5_a5a5);
}

#[test]
fn input_v1_validates_struct_prefixes_and_rejects_aliases() {
    let event = input_event();
    let mut bytes = [0u8; 44];
    let mut needed = 0usize;
    assert_eq!(
        unsafe { sc_input_encode_v1(ptr::null(), ptr::null_mut(), 0, &mut needed) },
        SC_INVALID_ARGUMENT
    );
    assert_eq!(
        unsafe { sc_input_encode_v1(&event, ptr::null_mut(), 0, ptr::null_mut()) },
        SC_INVALID_ARGUMENT
    );
    let short = VersionPrefix {
        struct_size: size_of::<VersionPrefix>() as u32,
        api_version: SC_API_VERSION_V1,
    };
    assert_eq!(
        unsafe {
            sc_input_encode_v1(
                (&short as *const VersionPrefix).cast(),
                bytes.as_mut_ptr(),
                bytes.len(),
                &mut needed,
            )
        },
        SC_INVALID_ARGUMENT
    );

    let mut short_alias = [0xa5a5_a5a5_a5a5_a5a5usize];
    assert_eq!(
        unsafe {
            sc_input_encode_v1(
                &event,
                short_alias.as_mut_ptr().cast(),
                1,
                short_alias.as_mut_ptr(),
            )
        },
        SC_INVALID_ARGUMENT
    );
    assert_eq!(short_alias, [0xa5a5_a5a5_a5a5_a5a5usize]);

    let mut sequenced_event_storage = input_event();
    assert_eq!(
        unsafe {
            sc_input_sequenced_encode_v1(
                &sequenced_event_storage,
                7,
                (&mut sequenced_event_storage as *mut ScInputEventV1).cast(),
                SC_INPUT_SEQUENCED_RECORD_V1_SIZE,
                &mut needed,
            )
        },
        SC_INVALID_ARGUMENT
    );
    let long = OversizedInputEvent {
        known: ScInputEventV1 {
            struct_size: size_of::<OversizedInputEvent>() as u32,
            ..event
        },
        future: 0x1122_3344_5566_7788,
    };
    assert_eq!(
        unsafe { sc_input_encode_v1(&long.known, bytes.as_mut_ptr(), bytes.len(), &mut needed,) },
        SC_OK
    );

    let mut output = OversizedInputEvent {
        known: ScInputEventV1 {
            struct_size: size_of::<OversizedInputEvent>() as u32,
            ..event
        },
        future: 0xa5a5_a5a5_a5a5_a5a5,
    };
    assert_eq!(
        unsafe { sc_input_decode_v1(ptr::null(), 44, &mut output.known) },
        SC_INVALID_ARGUMENT
    );
    assert_eq!(
        unsafe { sc_input_decode_v1(bytes.as_ptr(), 44, ptr::null_mut()) },
        SC_INVALID_ARGUMENT
    );
    assert_eq!(
        unsafe { sc_input_decode_v1(bytes.as_ptr(), bytes.len(), &mut output.known) },
        SC_OK
    );
    assert_eq!(output.future, 0xa5a5_a5a5_a5a5_a5a5);
    assert_eq!(
        unsafe {
            sc_input_decode_v1(
                bytes.as_ptr(),
                bytes.len(),
                (&mut { short } as *mut VersionPrefix).cast(),
            )
        },
        SC_INVALID_ARGUMENT
    );

    let mut event_storage = input_event();
    assert_eq!(
        unsafe {
            sc_input_encode_v1(
                &event_storage,
                (&mut event_storage as *mut ScInputEventV1).cast(),
                44,
                &mut needed,
            )
        },
        SC_INVALID_ARGUMENT
    );

    let mut alias_storage = [0u64; 8];
    alias_storage[0] =
        u64::from(size_of::<ScInputEventV1>() as u32) | (u64::from(SC_API_VERSION_V1) << 32);
    assert_eq!(
        unsafe {
            sc_input_decode_v1(
                alias_storage.as_ptr().cast(),
                44,
                alias_storage.as_mut_ptr().cast(),
            )
        },
        SC_INVALID_ARGUMENT
    );
    assert_eq!(
        unsafe {
            sc_input_encode_v1(
                &event,
                alias_storage.as_mut_ptr().cast(),
                44,
                alias_storage.as_mut_ptr().cast(),
            )
        },
        SC_INVALID_ARGUMENT
    );

    let mut sequenced_alias_storage = [0u64; 8];
    sequenced_alias_storage[0] =
        u64::from(size_of::<ScInputEventV1>() as u32) | (u64::from(SC_API_VERSION_V1) << 32);
    let mut sequence = 7u64;
    assert_eq!(
        unsafe {
            sc_input_sequenced_decode_v1(
                sequenced_alias_storage.as_ptr().cast(),
                SC_INPUT_SEQUENCED_RECORD_V1_SIZE,
                sequenced_alias_storage.as_mut_ptr().cast(),
                &mut sequence,
            )
        },
        SC_INVALID_ARGUMENT
    );
    let mut sequenced_bytes = [0u8; SC_INPUT_SEQUENCED_RECORD_V1_SIZE];
    let mut short_sequenced_alias = [0x5a5a_5a5a_5a5a_5a5ausize];
    assert_eq!(
        unsafe {
            sc_input_sequenced_encode_v1(
                &event,
                7,
                short_sequenced_alias.as_mut_ptr().cast(),
                1,
                short_sequenced_alias.as_mut_ptr(),
            )
        },
        SC_INVALID_ARGUMENT
    );
    assert_eq!(short_sequenced_alias, [0x5a5a_5a5a_5a5a_5a5ausize]);
    assert_eq!(
        unsafe {
            sc_input_sequenced_encode_v1(
                &event,
                7,
                sequenced_bytes.as_mut_ptr(),
                sequenced_bytes.len(),
                sequenced_bytes.as_mut_ptr().cast(),
            )
        },
        SC_INVALID_ARGUMENT
    );
    assert_eq!(
        unsafe {
            sc_input_sequenced_decode_v1(
                sequenced_bytes.as_ptr(),
                sequenced_bytes.len(),
                &mut output.known,
                (&mut output.known.timestamp_ms as *mut u64).cast(),
            )
        },
        SC_INVALID_ARGUMENT
    );
}

#[test]
fn safe_header_encoder_rejects_oversize_without_narrowing() {
    let mut header = [0u8; 6];
    assert_eq!(
        superconnect_core::encode_frame_header(9, 10, MAX_PAYLOAD + 1, &mut header),
        Err(FrameError::TooLarge)
    );
    assert_eq!(
        superconnect_core::encode_frame_header(9, 10, 1, &mut header),
        Ok(6)
    );
    assert_eq!(header, [9, 10, 1, 0, 0, 0]);

    let mut full = [0u8; 7];
    assert_eq!(encode_frame(9, 10, &[0xcc], &mut full), Ok(7));
    assert_eq!(&full[..6], &header);
}

#[test]
fn decoder_rejects_impossible_declaration_at_the_configured_limit() {
    let config = ScFrameDecoderConfigV1 {
        max_buffered_bytes: 7,
        ..config()
    };
    let mut decoder = ptr::null_mut();
    assert_eq!(
        unsafe { sc_frame_decoder_new_v1(&config, &mut decoder) },
        SC_OK
    );
    let oversized_header = [1, 0, 2, 0, 0, 0];
    assert_eq!(
        unsafe { sc_frame_decoder_push_v1(decoder, oversized_header.as_ptr(), 6) },
        SC_OK
    );
    assert_eq!(
        unsafe { sc_frame_decoder_next_v1(decoder, &mut view()) },
        SC_FRAME_TOO_LARGE
    );
    assert_eq!(
        unsafe { sc_frame_decoder_next_v1(decoder, &mut view()) },
        SC_DECODER_POISONED
    );
    assert_eq!(unsafe { sc_frame_decoder_reset_v1(decoder) }, SC_OK);
    let at_limit = [1, 0, 1, 0, 0, 0, 0x7a];
    assert_eq!(
        unsafe { sc_frame_decoder_push_v1(decoder, at_limit.as_ptr(), 7) },
        SC_OK
    );
    let mut next = view();
    assert_eq!(
        unsafe { sc_frame_decoder_next_v1(decoder, &mut next) },
        SC_OK
    );
    assert_eq!(next.payload_length, 1);
    assert_eq!(
        unsafe { sc_frame_decoder_consume_v1(decoder, next.generation) },
        SC_OK
    );
    assert_eq!(unsafe { sc_frame_decoder_free_v1(decoder) }, SC_OK);
}
