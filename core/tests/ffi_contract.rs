use std::mem::size_of;
use std::ptr;

use sha2::{Digest, Sha256};
use superconnect_core::{
    sc_core_abi_identity_v1, sc_core_abi_version_v1, sc_core_test_panic_v1,
    sc_frame_decoder_consume_v1, sc_frame_decoder_free_v1, sc_frame_decoder_new_v1,
    sc_frame_decoder_next_v1, sc_frame_decoder_push_v1, sc_frame_decoder_reset_v1,
    sc_frame_encode_v1, FrameDecoder, FrameError, ScFrameDecoderConfigV1, ScFrameDecoderV1,
    ScFrameV1, ScFrameViewV1, SC_API_VERSION_V1, SC_BUFFER_TOO_SMALL, SC_CALLBACK_ABORTED,
    SC_CORE_CANONICAL_ABI_ID_V1, SC_CORE_CANONICAL_ABI_TARGET_V1, SC_CORE_CANONICAL_ABI_VARIANT_V1,
    SC_DECODER_POISONED, SC_FRAME_TOO_LARGE, SC_INTERNAL_ERROR, SC_INVALID_ARGUMENT, SC_NO_FRAME,
    SC_OK, SC_STALE_VIEW, SC_UNSUPPORTED_VERSION,
};

const MAX_BUFFERED_BYTES: usize = 16 * 1024 * 1024 + 6;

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
    assert!(!decoder.is_null());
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

#[test]
fn abi_version_and_status_values_are_stable() {
    let manifest = include_bytes!(env!("SC_CORE_ABI_MANIFEST_PATH"));
    let digest = Sha256::digest(manifest);
    let manifest_identity = u64::from_be_bytes(digest[..8].try_into().unwrap());
    let manifest_document: serde_json::Value = serde_json::from_slice(manifest).unwrap();
    assert_eq!(sc_core_abi_version_v1(), 1);
    assert_eq!(sc_core_abi_identity_v1(), SC_CORE_CANONICAL_ABI_ID_V1);
    assert_eq!(SC_CORE_CANONICAL_ABI_ID_V1, manifest_identity);
    assert_eq!(manifest_document["target"], SC_CORE_CANONICAL_ABI_TARGET_V1);
    assert_eq!(
        manifest_document["variant"],
        SC_CORE_CANONICAL_ABI_VARIANT_V1
    );
    #[cfg(feature = "connection-recovery")]
    assert_eq!(SC_CORE_CANONICAL_ABI_VARIANT_V1, "full");
    #[cfg(not(feature = "connection-recovery"))]
    assert_eq!(SC_CORE_CANONICAL_ABI_VARIANT_V1, "minimal");
    assert_ne!(SC_CORE_CANONICAL_ABI_ID_V1, 0);
    assert_eq!(SC_OK, 0);
    assert_eq!(SC_INVALID_ARGUMENT, 1);
    assert_eq!(SC_CALLBACK_ABORTED, 3);
    assert_eq!(SC_INTERNAL_ERROR, 4);
    assert_eq!(SC_BUFFER_TOO_SMALL, 5);
    assert_eq!(SC_NO_FRAME, 6);
    assert_eq!(SC_STALE_VIEW, 7);
    assert_eq!(SC_UNSUPPORTED_VERSION, 8);
    assert_eq!(SC_DECODER_POISONED, 9);
}

#[test]
fn pointer_length_combinations_fail_closed() {
    let payload = [0xabu8];
    let mut output = [0u8; 7];
    let mut needed = 0usize;
    let mut frame = ScFrameV1 {
        struct_size: size_of::<ScFrameV1>() as u32,
        api_version: SC_API_VERSION_V1,
        channel: 1,
        flags: 2,
        reserved: 0,
        payload: ptr::null(),
        payload_length: 0,
    };

    assert_eq!(
        unsafe { sc_frame_encode_v1(&frame, output.as_mut_ptr(), 6, &mut needed) },
        SC_OK
    );
    assert_eq!(needed, 6);

    frame.payload_length = 1;
    assert_eq!(
        unsafe { sc_frame_encode_v1(&frame, output.as_mut_ptr(), output.len(), &mut needed) },
        SC_INVALID_ARGUMENT
    );
    frame.payload = payload.as_ptr();
    frame.payload_length = 0;
    assert_eq!(
        unsafe { sc_frame_encode_v1(&frame, output.as_mut_ptr(), 6, &mut needed) },
        SC_OK
    );
    assert_eq!(
        unsafe { sc_frame_encode_v1(&frame, ptr::null_mut(), 1, &mut needed) },
        SC_INVALID_ARGUMENT
    );
    assert_eq!(
        unsafe { sc_frame_encode_v1(&frame, ptr::null_mut(), 0, &mut needed) },
        SC_BUFFER_TOO_SMALL
    );
    assert_eq!(needed, 6);
    assert_eq!(
        unsafe { sc_frame_encode_v1(&frame, output.as_mut_ptr(), output.len(), ptr::null_mut()) },
        SC_INVALID_ARGUMENT
    );

    let decoder = decoder();
    assert_eq!(
        unsafe { sc_frame_decoder_push_v1(decoder, ptr::null(), 0) },
        SC_OK
    );
    assert_eq!(
        unsafe { sc_frame_decoder_push_v1(decoder, ptr::null(), 1) },
        SC_INVALID_ARGUMENT
    );
    assert_eq!(
        unsafe { sc_frame_decoder_push_v1(decoder, payload.as_ptr(), 0) },
        SC_OK
    );
    assert_eq!(
        unsafe { sc_frame_decoder_push_v1(ptr::null_mut(), ptr::null(), 0) },
        SC_INVALID_ARGUMENT
    );
    assert_eq!(unsafe { sc_frame_decoder_free_v1(decoder) }, SC_OK);
    assert_eq!(unsafe { sc_frame_decoder_free_v1(ptr::null_mut()) }, SC_OK);

    let mut unused = ptr::null_mut();
    assert_eq!(
        unsafe { sc_frame_decoder_new_v1(ptr::null(), &mut unused) },
        SC_INVALID_ARGUMENT
    );
    assert_eq!(
        unsafe { sc_frame_decoder_new_v1(&config(), ptr::null_mut()) },
        SC_INVALID_ARGUMENT
    );
}

#[repr(C)]
struct OversizedConfig {
    known: ScFrameDecoderConfigV1,
    future: u64,
}

#[repr(C, align(8))]
struct VersionPrefix {
    struct_size: u32,
    api_version: u32,
}

#[repr(C)]
struct OversizedView {
    known: ScFrameViewV1,
    future: u64,
}

#[test]
fn versioned_structs_reject_short_and_accept_long_known_prefixes() {
    let mut output = ptr::null_mut();
    let short = VersionPrefix {
        struct_size: size_of::<VersionPrefix>() as u32,
        api_version: SC_API_VERSION_V1,
    };
    assert_eq!(
        unsafe {
            sc_frame_decoder_new_v1(
                (&short as *const VersionPrefix).cast::<ScFrameDecoderConfigV1>(),
                &mut output,
            )
        },
        SC_INVALID_ARGUMENT
    );
    assert!(output.is_null());

    let mut wrong_version = config();
    wrong_version.api_version = 99;
    assert_eq!(
        unsafe { sc_frame_decoder_new_v1(&wrong_version, &mut output) },
        SC_UNSUPPORTED_VERSION
    );

    let mut excessive = config();
    excessive.max_buffered_bytes = 16 * 1024 * 1024 + 7;
    assert_eq!(
        unsafe { sc_frame_decoder_new_v1(&excessive, &mut output) },
        SC_INVALID_ARGUMENT
    );

    let long = OversizedConfig {
        known: ScFrameDecoderConfigV1 {
            struct_size: size_of::<OversizedConfig>() as u32,
            ..config()
        },
        future: 0x1122_3344_5566_7788,
    };
    assert_eq!(
        unsafe { sc_frame_decoder_new_v1(&long.known, &mut output) },
        SC_OK
    );

    let bytes = [7u8, 9, 0, 0, 0, 0];
    assert_eq!(
        unsafe { sc_frame_decoder_push_v1(output, bytes.as_ptr(), bytes.len()) },
        SC_OK
    );
    let mut short_view = VersionPrefix {
        struct_size: size_of::<VersionPrefix>() as u32,
        api_version: SC_API_VERSION_V1,
    };
    assert_eq!(
        unsafe {
            sc_frame_decoder_next_v1(
                output,
                (&mut short_view as *mut VersionPrefix).cast::<ScFrameViewV1>(),
            )
        },
        SC_INVALID_ARGUMENT
    );
    let mut long_view = OversizedView {
        known: ScFrameViewV1 {
            struct_size: size_of::<OversizedView>() as u32,
            ..view()
        },
        future: 0xa5a5_a5a5_a5a5_a5a5,
    };
    assert_eq!(
        unsafe { sc_frame_decoder_next_v1(output, &mut long_view.known) },
        SC_OK
    );
    assert_eq!(long_view.known.channel, 7);
    assert_eq!(long_view.future, 0xa5a5_a5a5_a5a5_a5a5);
    assert_eq!(unsafe { sc_frame_decoder_free_v1(output) }, SC_OK);
}

#[test]
fn encode_reports_needed_without_partial_output() {
    let payload = *b"hi";
    let frame = ScFrameV1 {
        struct_size: size_of::<ScFrameV1>() as u32,
        api_version: SC_API_VERSION_V1,
        channel: 3,
        flags: 4,
        reserved: 0,
        payload: payload.as_ptr(),
        payload_length: payload.len(),
    };
    let mut output = [0xa5u8; 8];
    let mut needed = 0usize;
    assert_eq!(
        unsafe { sc_frame_encode_v1(&frame, output.as_mut_ptr(), 7, &mut needed) },
        SC_BUFFER_TOO_SMALL
    );
    assert_eq!(needed, 8);
    assert_eq!(output, [0xa5; 8]);

    assert_eq!(
        unsafe { sc_frame_encode_v1(&frame, output.as_mut_ptr(), output.len(), &mut needed) },
        SC_OK
    );
    assert_eq!(needed, 8);
    assert_eq!(output, [3, 4, 2, 0, 0, 0, b'h', b'i']);
}

#[test]
fn push_next_consume_yields_coalesced_frames_in_order() {
    let decoder = decoder();
    let bytes = [1u8, 2, 1, 0, 0, 0, 0xaa, 3, 4, 2, 0, 0, 0, 0xbb, 0xcc];
    assert_eq!(
        unsafe { sc_frame_decoder_push_v1(decoder, bytes.as_ptr(), bytes.len()) },
        SC_OK
    );

    let mut first = view();
    assert_eq!(
        unsafe { sc_frame_decoder_next_v1(decoder, &mut first) },
        SC_OK
    );
    assert_eq!((first.channel, first.flags), (1, 2));
    assert_eq!(
        unsafe { std::slice::from_raw_parts(first.payload, first.payload_length) },
        [0xaa]
    );
    let mut repeated = view();
    assert_eq!(
        unsafe { sc_frame_decoder_next_v1(decoder, &mut repeated) },
        SC_OK
    );
    assert_eq!(repeated.generation, first.generation);
    assert_eq!(
        unsafe { sc_frame_decoder_consume_v1(decoder, first.generation) },
        SC_OK
    );

    let mut second = view();
    assert_eq!(
        unsafe { sc_frame_decoder_next_v1(decoder, &mut second) },
        SC_OK
    );
    assert_eq!((second.channel, second.flags), (3, 4));
    assert_eq!(
        unsafe { std::slice::from_raw_parts(second.payload, second.payload_length) },
        [0xbb, 0xcc]
    );
    assert_ne!(second.generation, first.generation);
    assert_eq!(
        unsafe { sc_frame_decoder_consume_v1(decoder, second.generation) },
        SC_OK
    );
    assert_eq!(
        unsafe { sc_frame_decoder_next_v1(decoder, &mut view()) },
        SC_NO_FRAME
    );
    assert_eq!(unsafe { sc_frame_decoder_free_v1(decoder) }, SC_OK);
}

#[test]
fn reset_invalidates_prior_peek_generation() {
    let decoder = decoder();
    let bytes = [5u8, 6, 0, 0, 0, 0];
    assert_eq!(
        unsafe { sc_frame_decoder_push_v1(decoder, bytes.as_ptr(), bytes.len()) },
        SC_OK
    );
    let mut frame = view();
    assert_eq!(
        unsafe { sc_frame_decoder_next_v1(decoder, &mut frame) },
        SC_OK
    );
    assert_eq!(unsafe { sc_frame_decoder_reset_v1(decoder) }, SC_OK);
    assert_eq!(
        unsafe { sc_frame_decoder_consume_v1(decoder, frame.generation) },
        SC_STALE_VIEW
    );
    assert_eq!(unsafe { sc_frame_decoder_free_v1(decoder) }, SC_OK);
}

#[test]
fn all_decoders_reject_over_limit_length_before_pointer_validation() {
    let decoder = decoder();
    assert_eq!(
        unsafe { sc_frame_decoder_push_v1(decoder, ptr::null(), MAX_BUFFERED_BYTES + 1) },
        SC_FRAME_TOO_LARGE
    );
    assert_eq!(unsafe { sc_frame_decoder_free_v1(decoder) }, SC_OK);
}

#[test]
fn consume_advances_view_without_shifting_coalesced_storage() {
    let decoder = decoder();
    let bytes = [1u8, 2, 1, 0, 0, 0, 0xaa, 3, 4, 1, 0, 0, 0, 0xbb];
    assert_eq!(
        unsafe { sc_frame_decoder_push_v1(decoder, bytes.as_ptr(), bytes.len()) },
        SC_OK
    );
    let mut first = view();
    assert_eq!(
        unsafe { sc_frame_decoder_next_v1(decoder, &mut first) },
        SC_OK
    );
    assert_eq!(
        unsafe { sc_frame_decoder_consume_v1(decoder, first.generation) },
        SC_OK
    );
    let third_bytes = [5u8, 6, 1, 0, 0, 0, 0xcc];
    assert_eq!(
        unsafe { sc_frame_decoder_push_v1(decoder, third_bytes.as_ptr(), third_bytes.len()) },
        SC_OK
    );
    let mut second = view();
    assert_eq!(
        unsafe { sc_frame_decoder_next_v1(decoder, &mut second) },
        SC_OK
    );
    assert_eq!(second.payload as usize - first.payload as usize, 7);
    assert_eq!(
        unsafe { std::slice::from_raw_parts(second.payload, second.payload_length) },
        [0xbb]
    );
    assert_eq!(
        unsafe { sc_frame_decoder_consume_v1(decoder, second.generation) },
        SC_OK
    );
    let mut third = view();
    assert_eq!(
        unsafe { sc_frame_decoder_next_v1(decoder, &mut third) },
        SC_OK
    );
    assert_eq!(third.payload as usize - first.payload as usize, 14);
    assert_eq!(
        unsafe { std::slice::from_raw_parts(third.payload, third.payload_length) },
        [0xcc]
    );
    assert_eq!(unsafe { sc_frame_decoder_free_v1(decoder) }, SC_OK);
}

#[test]
fn encoders_reject_overlapping_or_wrapping_ranges_before_slicing() {
    let mut bytes = [3u8, 4, 2, 0, 0, 0, b'h', b'i'];
    let mut needed = 0usize;
    let mut frame = ScFrameV1 {
        struct_size: size_of::<ScFrameV1>() as u32,
        api_version: SC_API_VERSION_V1,
        channel: 3,
        flags: 4,
        reserved: 0,
        payload: unsafe { bytes.as_ptr().add(6) },
        payload_length: 2,
    };
    assert_eq!(
        unsafe { sc_frame_encode_v1(&frame, bytes.as_mut_ptr(), bytes.len(), &mut needed) },
        SC_INVALID_ARGUMENT
    );
    assert_eq!(bytes, [3, 4, 2, 0, 0, 0, b'h', b'i']);
    frame.payload = std::ptr::without_provenance(usize::MAX - 1);
    assert_eq!(
        unsafe { sc_frame_encode_v1(&frame, bytes.as_mut_ptr(), bytes.len(), &mut needed) },
        SC_INVALID_ARGUMENT
    );
    frame.payload = bytes.as_ptr().wrapping_add(6);
    assert_eq!(
        unsafe {
            sc_frame_encode_v1(
                &frame,
                std::ptr::without_provenance_mut(usize::MAX - 3),
                bytes.len(),
                &mut needed,
            )
        },
        SC_INVALID_ARGUMENT
    );

    let payload = *b"hi";
    let separate_frame = ScFrameV1 {
        payload: payload.as_ptr(),
        payload_length: payload.len(),
        ..frame
    };
    let mut aliased_length_and_output = [0xa5a5_a5a5_a5a5_a5a5u64; 2];
    let aliased_output = aliased_length_and_output.as_mut_ptr().cast::<u8>();
    let aliased_needed = aliased_length_and_output.as_mut_ptr().cast::<usize>();
    assert_eq!(
        unsafe { sc_frame_encode_v1(&separate_frame, aliased_output, 8, aliased_needed,) },
        SC_INVALID_ARGUMENT
    );
}

#[test]
fn direct_safe_decoder_clamps_requested_capacity_to_protocol_limit() {
    let mut decoder = FrameDecoder::new(usize::MAX);
    let oversized = vec![0u8; MAX_BUFFERED_BYTES + 1];
    assert_eq!(decoder.push(&oversized), Err(FrameError::TooLarge));
}

#[test]
fn deliberate_debug_panic_is_contained() {
    assert_eq!(sc_core_test_panic_v1(), SC_INTERNAL_ERROR);
}
