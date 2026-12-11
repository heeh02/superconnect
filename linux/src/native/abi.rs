use std::ffi::{c_char, c_void};
#[repr(C)]
#[derive(Default)]
pub struct Event {
    pub kind: u32,
    pub width: u32,
    pub height: u32,
    pub window_id: u64,
    pub key_sym: u64,
}
#[repr(C)]
#[derive(Default)]
pub struct Frame {
    pub data: *mut u8,
    pub size: u64,
    pub width: u32,
    pub height: u32,
    pub stride: u32,
    pub captured_monotonic_ns: u64,
}
#[repr(C)]
#[derive(Default)]
pub struct Packet {
    pub data: *mut u8,
    pub size: u64,
    pub pts: i64,
    pub flags: u32,
}
extern "C" {
    pub fn sc_linux_media_last_error_v1() -> *const c_char;
    pub fn sc_linux_x11_open_v1(out: *mut *mut c_void) -> i32;
    pub fn sc_linux_x11_close_v1(context: *mut c_void);
    pub fn sc_linux_x11_window_create_v1(
        context: *mut c_void,
        title: *const u8,
        len: u64,
        w: u32,
        h: u32,
        out: *mut u64,
    ) -> i32;
    pub fn sc_linux_x11_window_destroy_v1(context: *mut c_void, window: u64) -> i32;
    pub fn sc_linux_x11_window_set_title_v1(
        context: *mut c_void,
        window: u64,
        text: *const u8,
        len: u64,
    ) -> i32;
    pub fn sc_linux_x11_window_set_status_v1(
        context: *mut c_void,
        window: u64,
        text: *const u8,
        len: u64,
    ) -> i32;
    pub fn sc_linux_x11_poll_event_v1(context: *mut c_void, out: *mut Event) -> i32;
    pub fn sc_linux_x11_capture_bgra_v1(context: *mut c_void, window: u64, out: *mut Frame) -> i32;
    pub fn sc_linux_x11_present_bgra_v1(
        context: *mut c_void,
        window: u64,
        frame: *const Frame,
    ) -> i32;
    pub fn sc_linux_bgra_frame_free_v1(frame: *mut Frame);
    pub fn sc_linux_h264_encoder_create_v1(
        w: u32,
        h: u32,
        fps_num: u32,
        fps_den: u32,
        bitrate: u32,
        out: *mut *mut c_void,
    ) -> i32;
    pub fn sc_linux_h264_encode_bgra_v1(
        encoder: *mut c_void,
        frame: *const Frame,
        pts: i64,
        force_idr: u32,
        out: *mut Packet,
    ) -> i32;
    pub fn sc_linux_h264_encoder_destroy_v1(encoder: *mut c_void);
    pub fn sc_linux_h264_packet_free_v1(packet: *mut Packet);
    pub fn sc_linux_h264_decoder_create_v1(out: *mut *mut c_void) -> i32;
    pub fn sc_linux_h264_decode_v1(
        decoder: *mut c_void,
        bytes: *const u8,
        len: u64,
        pts: i64,
        out: *mut Frame,
        out_pts: *mut i64,
        out_key: *mut u32,
    ) -> i32;
    pub fn sc_linux_h264_decoder_destroy_v1(decoder: *mut c_void);
}
