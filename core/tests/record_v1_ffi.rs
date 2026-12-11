use std::mem::{align_of, offset_of, size_of};
use std::ptr;

use superconnect_core::{
    sc_record_context_derive_v1, sc_record_open_v1, sc_record_opener_free_v1,
    sc_record_opener_new_v1, sc_record_seal_v1, sc_record_sealer_free_v1, sc_record_sealer_new_v1,
    ScRecordConfigV1, ScRecordContextRequestV1, ScRecordContextV1, ScRecordOpenerV1,
    ScRecordSealerV1, SC_API_VERSION_V1, SC_AUTHENTICATION_FAILED, SC_BUFFER_TOO_SMALL,
    SC_INVALID_ARGUMENT, SC_OK, SC_RECORD_REPLAYED, SC_RECORD_TOO_LARGE,
};

const DIRECTION_FORWARD: u8 = 1;
const DIRECTION_REVERSE: u8 = 2;
const TYPE_CONTROL: u8 = 1;
const TYPE_VIDEO: u8 = 2;
const TYPE_INPUT: u8 = 3;

fn config(direction: u8) -> ScRecordConfigV1 {
    ScRecordConfigV1 {
        struct_size: size_of::<ScRecordConfigV1>() as u32,
        api_version: SC_API_VERSION_V1,
        pair_secret: [0x11; 32],
        session_context: [0x22; 32],
        session_generation: 0x0102_0304_0506_0708,
        max_plaintext_bytes: 64,
        direction,
        reserved: [0; 7],
    }
}

fn context_request() -> ScRecordContextRequestV1 {
    let mut request = ScRecordContextRequestV1 {
        struct_size: size_of::<ScRecordContextRequestV1>() as u32,
        api_version: SC_API_VERSION_V1,
        initiator_peer_id_length: 8,
        responder_peer_id_length: 8,
        reserved: [0; 2],
        responder_challenge: [0x33; 32],
        initiator_challenge: [0x44; 32],
        initiator_peer_id: [0; 128],
        responder_peer_id: [0; 128],
    };
    request.initiator_peer_id[..8].copy_from_slice(b"mac-peer");
    request.responder_peer_id[..8].copy_from_slice(b"pad-peer");
    request
}

struct Handles {
    sealer: *mut ScRecordSealerV1,
    opener: *mut ScRecordOpenerV1,
}

impl Handles {
    fn new(direction: u8) -> Self {
        let config = config(direction);
        let mut sealer = ptr::null_mut();
        let mut opener = ptr::null_mut();
        assert_eq!(
            unsafe { sc_record_sealer_new_v1(&config, &mut sealer) },
            SC_OK
        );
        assert_eq!(
            unsafe { sc_record_opener_new_v1(&config, &mut opener) },
            SC_OK
        );
        assert!(!sealer.is_null());
        assert!(!opener.is_null());
        Self { sealer, opener }
    }
}

impl Drop for Handles {
    fn drop(&mut self) {
        assert_eq!(unsafe { sc_record_sealer_free_v1(self.sealer) }, SC_OK);
        assert_eq!(unsafe { sc_record_opener_free_v1(self.opener) }, SC_OK);
    }
}

fn seal(handle: *mut ScRecordSealerV1, record_type: u8, flags: u8, plaintext: &[u8]) -> Vec<u8> {
    let mut needed = usize::MAX;
    assert_eq!(
        unsafe {
            sc_record_seal_v1(
                handle,
                record_type,
                flags,
                plaintext.as_ptr(),
                plaintext.len(),
                ptr::null_mut(),
                0,
                &mut needed,
            )
        },
        SC_BUFFER_TOO_SMALL
    );
    let mut output = vec![0xa5; needed];
    let mut written = usize::MAX;
    assert_eq!(
        unsafe {
            sc_record_seal_v1(
                handle,
                record_type,
                flags,
                plaintext.as_ptr(),
                plaintext.len(),
                output.as_mut_ptr(),
                output.len(),
                &mut written,
            )
        },
        SC_OK
    );
    assert_eq!(written, output.len());
    output
}

fn open(handle: *mut ScRecordOpenerV1, record_type: u8, record: &[u8]) -> (u8, Vec<u8>) {
    let mut needed = usize::MAX;
    let mut flags = 0x5a;
    assert_eq!(
        unsafe {
            sc_record_open_v1(
                handle,
                record_type,
                record.as_ptr(),
                record.len(),
                &mut flags,
                ptr::null_mut(),
                0,
                &mut needed,
            )
        },
        SC_BUFFER_TOO_SMALL
    );
    assert_eq!(flags, 0x5a);
    let mut output = vec![0xa5; needed.max(1)];
    let mut written = usize::MAX;
    assert_eq!(
        unsafe {
            sc_record_open_v1(
                handle,
                record_type,
                record.as_ptr(),
                record.len(),
                &mut flags,
                output.as_mut_ptr(),
                needed,
                &mut written,
            )
        },
        SC_OK
    );
    assert_eq!(written, needed);
    output.truncate(needed);
    (flags, output)
}

#[test]
fn record_ffi_layout_and_every_type_direction_round_trip_are_exact() {
    assert_eq!(size_of::<ScRecordConfigV1>(), 96);
    assert_eq!(align_of::<ScRecordConfigV1>(), 8);
    assert_eq!(offset_of!(ScRecordConfigV1, pair_secret), 8);
    assert_eq!(offset_of!(ScRecordConfigV1, session_context), 40);
    assert_eq!(offset_of!(ScRecordConfigV1, session_generation), 72);
    assert_eq!(offset_of!(ScRecordConfigV1, max_plaintext_bytes), 80);
    assert_eq!(offset_of!(ScRecordConfigV1, direction), 88);
    assert_eq!(size_of::<ScRecordContextRequestV1>(), 344);
    assert_eq!(size_of::<ScRecordContextV1>(), 48);
    let mut context = ScRecordContextV1 {
        struct_size: size_of::<ScRecordContextV1>() as u32,
        api_version: SC_API_VERSION_V1,
        bytes: [0xa5; 32],
        session_generation: u64::MAX,
    };
    assert_eq!(
        unsafe { sc_record_context_derive_v1(&context_request(), &mut context) },
        SC_OK
    );
    assert_eq!(
        context.bytes,
        [
            0x59, 0x42, 0xc4, 0xb5, 0xe2, 0x8c, 0x86, 0x34, 0x6f, 0xee, 0x97, 0x65, 0xf4, 0x5f,
            0x7d, 0xec, 0xa8, 0x5d, 0x45, 0x05, 0x47, 0xcf, 0x24, 0x10, 0x5d, 0xea, 0xda, 0x79,
            0x42, 0x85, 0xa2, 0x18,
        ]
    );
    assert_eq!(context.session_generation, 0x3486_8ce2_b5c4_4259);

    for direction in [DIRECTION_FORWARD, DIRECTION_REVERSE] {
        for record_type in [TYPE_CONTROL, TYPE_VIDEO, TYPE_INPUT] {
            let handles = Handles::new(direction);
            let record = seal(handles.sealer, record_type, 0xa5, b"ffi payload");
            assert_eq!(
                open(handles.opener, record_type, &record),
                (0xa5, b"ffi payload".to_vec())
            );
        }
    }
}

#[test]
fn size_queries_and_small_buffers_do_not_consume_or_mutate_outputs() {
    let first = Handles::new(DIRECTION_FORWARD);
    let second = Handles::new(DIRECTION_FORWARD);
    let plaintext = b"atomic";
    let mut needed = 77;
    assert_eq!(
        unsafe {
            sc_record_seal_v1(
                first.sealer,
                TYPE_CONTROL,
                0,
                plaintext.as_ptr(),
                plaintext.len(),
                ptr::null_mut(),
                0,
                &mut needed,
            )
        },
        SC_BUFFER_TOO_SMALL
    );
    let mut short = vec![0xa5; needed - 1];
    let short_before = short.clone();
    assert_eq!(
        unsafe {
            sc_record_seal_v1(
                first.sealer,
                TYPE_CONTROL,
                0,
                plaintext.as_ptr(),
                plaintext.len(),
                short.as_mut_ptr(),
                short.len(),
                &mut needed,
            )
        },
        SC_BUFFER_TOO_SMALL
    );
    assert_eq!(short, short_before);
    let first_record = seal(first.sealer, TYPE_CONTROL, 0, plaintext);
    let second_record = seal(second.sealer, TYPE_CONTROL, 0, plaintext);
    assert_eq!(first_record, second_record);

    let mut open_needed = 88;
    let mut open_flags = 0x5a;
    assert_eq!(
        unsafe {
            sc_record_open_v1(
                first.opener,
                TYPE_CONTROL,
                first_record.as_ptr(),
                first_record.len(),
                &mut open_flags,
                ptr::null_mut(),
                0,
                &mut open_needed,
            )
        },
        SC_BUFFER_TOO_SMALL
    );
    assert_eq!(open_needed, plaintext.len());
    assert_eq!(open_flags, 0x5a);
    let mut open_short = vec![0xa5; plaintext.len() - 1];
    let open_short_before = open_short.clone();
    assert_eq!(
        unsafe {
            sc_record_open_v1(
                first.opener,
                TYPE_CONTROL,
                first_record.as_ptr(),
                first_record.len(),
                &mut open_flags,
                open_short.as_mut_ptr(),
                open_short.len(),
                &mut open_needed,
            )
        },
        SC_BUFFER_TOO_SMALL
    );
    assert_eq!(open_short, open_short_before);
    assert_eq!(open_flags, 0x5a);
    assert_eq!(
        open(first.opener, TYPE_CONTROL, &first_record),
        (0, plaintext.to_vec())
    );
    let mut replay_output = [0xa5; 6];
    let replay_before = replay_output;
    let mut replay_needed = 99;
    assert_eq!(
        unsafe {
            sc_record_open_v1(
                first.opener,
                TYPE_CONTROL,
                first_record.as_ptr(),
                first_record.len(),
                &mut open_flags,
                replay_output.as_mut_ptr(),
                replay_output.len(),
                &mut replay_needed,
            )
        },
        SC_RECORD_REPLAYED
    );
    assert_eq!(replay_output, replay_before);
    assert_eq!(open_flags, 0x5a);
    assert_eq!(replay_needed, 99);
}

#[test]
fn authentication_and_type_failures_preserve_output_and_state() {
    let handles = Handles::new(DIRECTION_FORWARD);
    let record = seal(handles.sealer, TYPE_VIDEO, 1, b"verified");
    let mut output = [0xa5; 8];
    let before = output;
    let mut needed = 73;
    let mut flags = 0x5a;
    assert_eq!(
        unsafe {
            sc_record_open_v1(
                handles.opener,
                TYPE_CONTROL,
                record.as_ptr(),
                record.len(),
                &mut flags,
                output.as_mut_ptr(),
                output.len(),
                &mut needed,
            )
        },
        SC_INVALID_ARGUMENT
    );
    assert_eq!(output, before);
    assert_eq!(needed, 73);
    assert_eq!(flags, 0x5a);

    let mut tampered = record.clone();
    *tampered.last_mut().unwrap() ^= 1;
    assert_eq!(
        unsafe {
            sc_record_open_v1(
                handles.opener,
                TYPE_VIDEO,
                tampered.as_ptr(),
                tampered.len(),
                &mut flags,
                output.as_mut_ptr(),
                output.len(),
                &mut needed,
            )
        },
        SC_AUTHENTICATION_FAILED
    );
    assert_eq!(output, before);
    assert_eq!(needed, 73);
    assert_eq!(flags, 0x5a);
    assert_eq!(
        open(handles.opener, TYPE_VIDEO, &record),
        (1, b"verified".to_vec())
    );
}

#[test]
fn invalid_configuration_and_pointer_aliases_fail_closed() {
    let mut invalid_context = context_request();
    invalid_context.initiator_challenge = [0; 32];
    let mut context_output = ScRecordContextV1 {
        struct_size: size_of::<ScRecordContextV1>() as u32,
        api_version: SC_API_VERSION_V1,
        bytes: [0xa5; 32],
        session_generation: u64::MAX,
    };
    let context_before = context_output.bytes;
    assert_eq!(
        unsafe { sc_record_context_derive_v1(&invalid_context, &mut context_output) },
        SC_INVALID_ARGUMENT
    );
    assert_eq!(context_output.bytes, context_before);
    assert_eq!(context_output.session_generation, u64::MAX);

    let mut invalid = config(DIRECTION_FORWARD);
    let sentinel = std::ptr::dangling_mut::<ScRecordSealerV1>();
    let mut output = sentinel;
    invalid.api_version += 1;
    assert_ne!(
        unsafe { sc_record_sealer_new_v1(&invalid, &mut output) },
        SC_OK
    );
    assert_eq!(output, sentinel);
    invalid = config(DIRECTION_FORWARD);
    invalid.reserved[0] = 1;
    assert_eq!(
        unsafe { sc_record_sealer_new_v1(&invalid, &mut output) },
        SC_INVALID_ARGUMENT
    );
    invalid = config(9);
    assert_eq!(
        unsafe { sc_record_sealer_new_v1(&invalid, &mut output) },
        SC_INVALID_ARGUMENT
    );
    invalid = config(DIRECTION_FORWARD);
    invalid.max_plaintext_bytes = 16 * 1024 * 1024 + 1;
    assert_eq!(
        unsafe { sc_record_sealer_new_v1(&invalid, &mut output) },
        SC_RECORD_TOO_LARGE
    );
    invalid = config(DIRECTION_FORWARD);
    invalid.pair_secret = [0; 32];
    assert_eq!(
        unsafe { sc_record_sealer_new_v1(&invalid, &mut output) },
        SC_INVALID_ARGUMENT
    );
    assert_eq!(unsafe { sc_record_sealer_free_v1(ptr::null_mut()) }, SC_OK);
    assert_eq!(unsafe { sc_record_opener_free_v1(ptr::null_mut()) }, SC_OK);

    let handles = Handles::new(DIRECTION_FORWARD);
    let mut bytes = [0xa5; 128];
    let mut needed = 0;
    assert_eq!(
        unsafe {
            sc_record_seal_v1(
                handles.sealer,
                TYPE_CONTROL,
                0,
                bytes.as_ptr(),
                8,
                bytes.as_mut_ptr(),
                bytes.len(),
                &mut needed,
            )
        },
        SC_INVALID_ARGUMENT
    );
    let misaligned_needed = unsafe { bytes.as_mut_ptr().add(1).cast::<usize>() };
    assert_eq!(
        unsafe {
            sc_record_seal_v1(
                handles.sealer,
                TYPE_CONTROL,
                0,
                ptr::null(),
                0,
                ptr::null_mut(),
                0,
                misaligned_needed,
            )
        },
        SC_INVALID_ARGUMENT
    );
    assert_eq!(
        unsafe {
            sc_record_seal_v1(
                handles.sealer,
                TYPE_CONTROL,
                0,
                ptr::null(),
                1,
                ptr::null_mut(),
                0,
                &mut needed,
            )
        },
        SC_INVALID_ARGUMENT
    );
}

#[test]
fn empty_records_and_oversize_requests_have_stable_two_call_behavior() {
    let handles = Handles::new(DIRECTION_REVERSE);
    let empty = seal(handles.sealer, TYPE_INPUT, 0, &[]);
    assert_eq!(empty.len(), 48);
    assert!(open(handles.opener, TYPE_INPUT, &empty).1.is_empty());

    let mut needed = 55;
    let oversized = [0_u8; 65];
    assert_eq!(
        unsafe {
            sc_record_seal_v1(
                handles.sealer,
                TYPE_INPUT,
                0,
                oversized.as_ptr(),
                oversized.len(),
                ptr::null_mut(),
                0,
                &mut needed,
            )
        },
        SC_RECORD_TOO_LARGE
    );
    assert_eq!(needed, 55);
}
