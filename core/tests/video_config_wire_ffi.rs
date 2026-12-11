use std::{mem::size_of, ptr};
use superconnect_core::{
    sc_video_config_wire_decode_v1, sc_video_config_wire_encode_v1, ScVideoConfigWireV1,
    SC_API_VERSION_V1, SC_BUFFER_TOO_SMALL, SC_INVALID_ARGUMENT, SC_OK, SC_VIDEO_CODEC_H264_V1,
    SC_VIDEO_HDR_OFF_V1,
};

fn sample() -> ScVideoConfigWireV1 {
    ScVideoConfigWireV1 {
        struct_size: size_of::<ScVideoConfigWireV1>() as u32,
        api_version: SC_API_VERSION_V1,
        codec: SC_VIDEO_CODEC_H264_V1,
        hdr: SC_VIDEO_HDR_OFF_V1,
        width: 1920,
        height: 1080,
        refresh_rate: 120,
        low_latency: 1,
        reserved_u8: [0; 3],
        reserved_u64: [0; 2],
    }
}

#[test]
fn video_config_wire_ffi_two_call_and_decode_are_atomic() {
    assert_eq!(size_of::<ScVideoConfigWireV1>(), 48);
    let input = sample();
    let mut needed = 0;
    assert_eq!(
        unsafe { sc_video_config_wire_encode_v1(&input, ptr::null_mut(), 0, &mut needed) },
        SC_BUFFER_TOO_SMALL
    );
    let mut wire = vec![0; needed];
    assert_eq!(
        unsafe {
            sc_video_config_wire_encode_v1(&input, wire.as_mut_ptr(), wire.len(), &mut needed)
        },
        SC_OK
    );
    let mut output = sample();
    output.width = 16;
    assert_eq!(
        unsafe { sc_video_config_wire_decode_v1(wire.as_ptr(), wire.len(), &mut output) },
        SC_OK
    );
    assert_eq!(output, input);
    let before = output;
    assert_eq!(
        unsafe { sc_video_config_wire_decode_v1(b"{}".as_ptr(), 2, &mut output) },
        SC_INVALID_ARGUMENT
    );
    assert_eq!(output, before);
}

#[test]
fn video_config_wire_ffi_rejects_invalid_records_and_aliases() {
    let mut input = sample();
    input.low_latency = 2;
    let mut needed = 0;
    assert_eq!(
        unsafe { sc_video_config_wire_encode_v1(&input, ptr::null_mut(), 0, &mut needed) },
        SC_INVALID_ARGUMENT
    );
    input = sample();
    assert_eq!(
        unsafe {
            sc_video_config_wire_encode_v1(
                &input,
                (&mut input as *mut ScVideoConfigWireV1).cast(),
                size_of::<ScVideoConfigWireV1>(),
                &mut needed,
            )
        },
        SC_INVALID_ARGUMENT
    );
}
