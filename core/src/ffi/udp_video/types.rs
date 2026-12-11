use crate::udp_video::{Frame, Reassembler};
use std::collections::VecDeque;

pub const SC_UDP_VIDEO_HEADER_SIZE: u32 = crate::udp_video::HEADER_SIZE as u32;
pub const SC_UDP_VIDEO_WIRE_VERSION: u32 = crate::udp_video::WIRE_VERSION as u32;
pub const SC_UDP_VIDEO_DEFAULT_PAYLOAD: u32 = crate::udp_video::DEFAULT_PAYLOAD as u32;
pub const SC_UDP_VIDEO_PROBE_SIZE: u32 = crate::udp_video::PROBE_SIZE as u32;
pub const SC_UDP_VIDEO_INCOMPLETE: u32 = 0;
pub const SC_UDP_VIDEO_FRAME: u32 = 1;
pub const SC_UDP_VIDEO_STALE: u32 = 2;
pub const SC_UDP_VIDEO_MALFORMED: u32 = 3;

#[repr(C)]
#[derive(Clone, Copy)]
pub struct ScUdpVideoPacketInfoV1 {
    pub struct_size: u32,
    pub api_version: u32,
    pub frame_seq: u32,
    pub gop_epoch: u32,
    pub fragment_index: u16,
    pub fragment_count: u16,
    pub is_keyframe: u32,
}

#[repr(C)]
#[derive(Clone, Copy)]
pub struct ScUdpVideoBytesViewV1 {
    pub struct_size: u32,
    pub api_version: u32,
    pub data: *const u8,
    pub length: usize,
    pub is_keyframe: u32,
    pub reserved: u32,
}

#[repr(C)]
#[derive(Clone, Copy)]
pub struct ScUdpVideoStateV1 {
    pub struct_size: u32,
    pub api_version: u32,
    pub needs_keyframe: u32,
    pub should_request_keyframe: u32,
    pub has_pending_epoch: u32,
    pub reserved: u32,
}

pub struct ScUdpVideoPacketBatchV1 {
    pub(super) packets: Vec<Vec<u8>>,
    pub(super) is_keyframe: bool,
}

#[derive(Default)]
pub struct ScUdpVideoReassemblerV1 {
    pub(super) inner: Reassembler,
    pub(super) outputs: VecDeque<Frame>,
    pub(super) borrowed_frame: Option<Frame>,
}

impl ScUdpVideoReassemblerV1 {
    pub(super) fn invalidate_outputs(&mut self) {
        self.outputs.clear();
        self.borrowed_frame = None;
    }
}
