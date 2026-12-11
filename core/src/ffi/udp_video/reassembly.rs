use super::super::{
    ffi_guard, versioned_pointer_status, ScStatus, SC_API_VERSION_V1, SC_INTERNAL_ERROR,
    SC_INVALID_ARGUMENT, SC_NO_FRAME, SC_OK,
};
use super::{
    input, valid_output, ScUdpVideoBytesViewV1, ScUdpVideoReassemblerV1, ScUdpVideoStateV1,
    SC_UDP_VIDEO_FRAME, SC_UDP_VIDEO_INCOMPLETE, SC_UDP_VIDEO_MALFORMED, SC_UDP_VIDEO_STALE,
};
use crate::udp_video::{ReassemblyOutput, MAX_DATAGRAM_BYTES};
use std::{mem::size_of, ptr};

#[no_mangle]
pub unsafe extern "C" fn sc_udp_video_reassembler_new_v1(
    output: *mut *mut ScUdpVideoReassemblerV1,
) -> ScStatus {
    ffi_guard(SC_INTERNAL_ERROR, || {
        if !valid_output(output) {
            return SC_INVALID_ARGUMENT;
        }
        output.write(Box::into_raw(Box::new(ScUdpVideoReassemblerV1::default())));
        SC_OK
    })
}

#[no_mangle]
pub unsafe extern "C" fn sc_udp_video_reassembler_free_v1(
    owner: *mut ScUdpVideoReassemblerV1,
) -> ScStatus {
    ffi_guard(SC_INTERNAL_ERROR, || {
        if !owner.is_null() {
            drop(Box::from_raw(owner));
        }
        SC_OK
    })
}

#[no_mangle]
pub unsafe extern "C" fn sc_udp_video_reassembler_reset_v1(
    owner: *mut ScUdpVideoReassemblerV1,
) -> ScStatus {
    ffi_guard(SC_INTERNAL_ERROR, || {
        let Some(owner) = owner.as_mut() else {
            return SC_INVALID_ARGUMENT;
        };
        owner.inner.reset();
        owner.invalidate_outputs();
        SC_OK
    })
}

#[no_mangle]
pub unsafe extern "C" fn sc_udp_video_reassembler_prepare_epoch_v1(
    owner: *mut ScUdpVideoReassemblerV1,
    epoch: u32,
    has_first_sequence: u32,
    first_sequence: u32,
) -> ScStatus {
    ffi_guard(SC_INTERNAL_ERROR, || {
        if has_first_sequence > 1 {
            return SC_INVALID_ARGUMENT;
        }
        let Some(owner) = owner.as_mut() else {
            return SC_INVALID_ARGUMENT;
        };
        owner.invalidate_outputs();
        owner
            .inner
            .prepare_epoch(epoch, (has_first_sequence != 0).then_some(first_sequence));
        SC_OK
    })
}

#[no_mangle]
pub unsafe extern "C" fn sc_udp_video_reassembler_activate_epoch_v1(
    owner: *mut ScUdpVideoReassemblerV1,
    activated: *mut u32,
) -> ScStatus {
    ffi_guard(SC_INTERNAL_ERROR, || {
        if !valid_output(activated) {
            return SC_INVALID_ARGUMENT;
        }
        let Some(owner) = owner.as_mut() else {
            return SC_INVALID_ARGUMENT;
        };
        owner.invalidate_outputs();
        match owner.inner.activate_pending_epoch() {
            Some(frames) => {
                owner.outputs.extend(frames);
                activated.write(1);
            }
            None => activated.write(0),
        }
        SC_OK
    })
}

#[no_mangle]
pub unsafe extern "C" fn sc_udp_video_reassembler_ingest_v1(
    owner: *mut ScUdpVideoReassemblerV1,
    bytes: *const u8,
    length: usize,
    kind: *mut u32,
) -> ScStatus {
    ffi_guard(SC_INTERNAL_ERROR, || {
        if !valid_output(kind) {
            return SC_INVALID_ARGUMENT;
        }
        let bytes = match input(bytes, length, MAX_DATAGRAM_BYTES) {
            Ok(value) => value,
            Err(status) => return status,
        };
        let Some(owner) = owner.as_mut() else {
            return SC_INVALID_ARGUMENT;
        };
        owner.invalidate_outputs();
        kind.write(match owner.inner.ingest(bytes) {
            ReassemblyOutput::Incomplete => SC_UDP_VIDEO_INCOMPLETE,
            ReassemblyOutput::Stale => SC_UDP_VIDEO_STALE,
            ReassemblyOutput::Malformed => SC_UDP_VIDEO_MALFORMED,
            ReassemblyOutput::Frame(frame) => {
                owner.outputs.push_back(frame);
                owner.outputs.extend(owner.inner.drain_ready_frames());
                SC_UDP_VIDEO_FRAME
            }
        });
        SC_OK
    })
}

#[no_mangle]
pub unsafe extern "C" fn sc_udp_video_reassembler_next_frame_v1(
    owner: *mut ScUdpVideoReassemblerV1,
    output: *mut ScUdpVideoBytesViewV1,
) -> ScStatus {
    ffi_guard(SC_INTERNAL_ERROR, || {
        let status = versioned_pointer_status(output);
        if status != SC_OK {
            return status;
        }
        let Some(owner) = owner.as_mut() else {
            return SC_INVALID_ARGUMENT;
        };
        owner.borrowed_frame = owner.outputs.pop_front();
        let Some(frame) = owner.borrowed_frame.as_ref() else {
            (*output).data = ptr::null();
            (*output).length = 0;
            (*output).is_keyframe = 0;
            return SC_NO_FRAME;
        };
        output.write(ScUdpVideoBytesViewV1 {
            struct_size: size_of::<ScUdpVideoBytesViewV1>() as u32,
            api_version: SC_API_VERSION_V1,
            data: frame.bytes.as_ptr(),
            length: frame.bytes.len(),
            is_keyframe: u32::from(frame.is_keyframe),
            reserved: 0,
        });
        SC_OK
    })
}

#[no_mangle]
pub unsafe extern "C" fn sc_udp_video_reassembler_state_v1(
    owner: *const ScUdpVideoReassemblerV1,
    output: *mut ScUdpVideoStateV1,
) -> ScStatus {
    ffi_guard(SC_INTERNAL_ERROR, || {
        let status = versioned_pointer_status(output);
        if status != SC_OK {
            return status;
        }
        let Some(owner) = owner.as_ref() else {
            return SC_INVALID_ARGUMENT;
        };
        output.write(ScUdpVideoStateV1 {
            struct_size: size_of::<ScUdpVideoStateV1>() as u32,
            api_version: SC_API_VERSION_V1,
            needs_keyframe: u32::from(owner.inner.needs_keyframe()),
            should_request_keyframe: u32::from(owner.inner.should_request_keyframe()),
            has_pending_epoch: u32::from(owner.inner.has_pending_epoch()),
            reserved: 0,
        });
        SC_OK
    })
}
