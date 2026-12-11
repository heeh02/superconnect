use super::super::{
    byte_ranges_are_disjoint, checked_byte_range, ffi_guard, versioned_pointer_status, ScStatus,
    SC_API_VERSION_V1, SC_BUFFER_TOO_SMALL, SC_FRAME_TOO_LARGE, SC_INTERNAL_ERROR,
    SC_INVALID_ARGUMENT, SC_NO_FRAME, SC_OK,
};
use super::{
    input, valid_output, ScUdpVideoBytesViewV1, ScUdpVideoPacketBatchV1, ScUdpVideoPacketInfoV1,
};
use crate::udp_video::{self, MAX_DATAGRAM_BYTES, MAX_INPUT_BYTES};
use std::{mem::size_of, ptr};

#[no_mangle]
pub unsafe extern "C" fn sc_udp_video_packetize_v1(
    prefix: *const u8,
    prefix_length: usize,
    frame: *const u8,
    frame_length: usize,
    frame_seq: u32,
    gop_epoch: u32,
    is_keyframe: u32,
    max_payload: usize,
    output: *mut *mut ScUdpVideoPacketBatchV1,
) -> ScStatus {
    ffi_guard(SC_INTERNAL_ERROR, || {
        if !valid_output(output) || is_keyframe > 1 {
            return SC_INVALID_ARGUMENT;
        }
        let prefix = match input(prefix, prefix_length, MAX_INPUT_BYTES) {
            Ok(value) => value,
            Err(status) => return status,
        };
        let frame = match input(frame, frame_length, MAX_INPUT_BYTES) {
            Ok(value) => value,
            Err(status) => return status,
        };
        let output_range =
            checked_byte_range(output.cast(), size_of::<*mut ScUdpVideoPacketBatchV1>()).unwrap();
        if !byte_ranges_are_disjoint(&[
            output_range,
            checked_byte_range(prefix.as_ptr(), prefix.len()).unwrap(),
        ]) || !byte_ranges_are_disjoint(&[
            output_range,
            checked_byte_range(frame.as_ptr(), frame.len()).unwrap(),
        ]) {
            return SC_INVALID_ARGUMENT;
        }
        output.write(ptr::null_mut());
        let packets = match udp_video::packetize(
            prefix,
            frame,
            frame_seq,
            gop_epoch,
            is_keyframe != 0,
            max_payload,
        ) {
            Ok(value) => value,
            Err(_) => return SC_FRAME_TOO_LARGE,
        };
        output.write(Box::into_raw(Box::new(ScUdpVideoPacketBatchV1 {
            packets,
            is_keyframe: is_keyframe != 0,
        })));
        SC_OK
    })
}

#[no_mangle]
pub unsafe extern "C" fn sc_udp_video_packet_batch_count_v1(
    batch: *const ScUdpVideoPacketBatchV1,
) -> usize {
    ffi_guard(0, || batch.as_ref().map_or(0, |value| value.packets.len()))
}

#[no_mangle]
pub unsafe extern "C" fn sc_udp_video_packet_batch_get_v1(
    batch: *const ScUdpVideoPacketBatchV1,
    index: usize,
    output: *mut ScUdpVideoBytesViewV1,
) -> ScStatus {
    ffi_guard(SC_INTERNAL_ERROR, || {
        let status = versioned_pointer_status(output);
        if status != SC_OK {
            return status;
        }
        let Some(batch) = batch.as_ref() else {
            return SC_INVALID_ARGUMENT;
        };
        let Some(bytes) = batch.packets.get(index) else {
            return SC_NO_FRAME;
        };
        output.write(ScUdpVideoBytesViewV1 {
            struct_size: size_of::<ScUdpVideoBytesViewV1>() as u32,
            api_version: SC_API_VERSION_V1,
            data: bytes.as_ptr(),
            length: bytes.len(),
            is_keyframe: u32::from(batch.is_keyframe),
            reserved: 0,
        });
        SC_OK
    })
}

#[no_mangle]
pub unsafe extern "C" fn sc_udp_video_packet_batch_free_v1(
    batch: *mut ScUdpVideoPacketBatchV1,
) -> ScStatus {
    ffi_guard(SC_INTERNAL_ERROR, || {
        if !batch.is_null() {
            drop(Box::from_raw(batch));
        }
        SC_OK
    })
}

#[no_mangle]
pub unsafe extern "C" fn sc_udp_video_packet_parse_v1(
    bytes: *const u8,
    length: usize,
    output: *mut ScUdpVideoPacketInfoV1,
) -> ScStatus {
    ffi_guard(SC_INTERNAL_ERROR, || {
        let status = versioned_pointer_status(output);
        if status != SC_OK {
            return status;
        }
        let bytes = match input(bytes, length, MAX_DATAGRAM_BYTES) {
            Ok(value) => value,
            Err(status) => return status,
        };
        let Some((header, _)) = udp_video::parse_packet(bytes) else {
            return SC_INVALID_ARGUMENT;
        };
        output.write(ScUdpVideoPacketInfoV1 {
            struct_size: size_of::<ScUdpVideoPacketInfoV1>() as u32,
            api_version: SC_API_VERSION_V1,
            frame_seq: header.frame_seq,
            gop_epoch: header.gop_epoch,
            fragment_index: header.fragment_index,
            fragment_count: header.fragment_count,
            is_keyframe: u32::from(header.is_keyframe),
        });
        SC_OK
    })
}

#[no_mangle]
pub unsafe extern "C" fn sc_udp_video_probe_encode_v1(
    token: u32,
    output: *mut u8,
    capacity: usize,
    needed: *mut usize,
) -> ScStatus {
    ffi_guard(SC_INTERNAL_ERROR, || {
        if !valid_output(needed) || (output.is_null() && capacity != 0) {
            return SC_INVALID_ARGUMENT;
        }
        let bytes = udp_video::encode_probe(token);
        if capacity < bytes.len() {
            needed.write(bytes.len());
            return SC_BUFFER_TOO_SMALL;
        }
        let Some(output_range) = checked_byte_range(output, bytes.len()) else {
            return SC_INVALID_ARGUMENT;
        };
        let needed_range = checked_byte_range(needed.cast(), size_of::<usize>()).unwrap();
        if !byte_ranges_are_disjoint(&[output_range, needed_range]) {
            return SC_INVALID_ARGUMENT;
        }
        ptr::copy_nonoverlapping(bytes.as_ptr(), output, bytes.len());
        needed.write(bytes.len());
        SC_OK
    })
}

#[no_mangle]
pub unsafe extern "C" fn sc_udp_video_probe_decode_v1(
    bytes: *const u8,
    length: usize,
    token: *mut u32,
) -> ScStatus {
    ffi_guard(SC_INTERNAL_ERROR, || {
        if !valid_output(token) {
            return SC_INVALID_ARGUMENT;
        }
        let bytes = match input(bytes, length, MAX_DATAGRAM_BYTES) {
            Ok(value) => value,
            Err(status) => return status,
        };
        let Some(value) = udp_video::parse_probe(bytes) else {
            return SC_INVALID_ARGUMENT;
        };
        token.write(value);
        SC_OK
    })
}
