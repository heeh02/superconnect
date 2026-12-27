use crate::{native::Frame, session::Role};
use std::net::SocketAddr;

pub type Generation = u64;
pub type OperationId = u64;
pub type WindowId = u64;
pub type RuntimeError = String;

#[derive(Clone, Copy, Debug)]
pub struct SourceOptions {
    pub fps: u32,
    pub bitrate_bps: u32,
}
impl Default for SourceOptions {
    fn default() -> Self {
        Self {
            fps: 30,
            bitrate_bps: 5_000_000,
        }
    }
}

pub struct DecodedFrame {
    pub generation: Generation,
    pub decoder_generation: u64,
    pub frame_id: u32,
    pub frame: Frame,
    pub pts: i64,
    /// Shared runtime clock at actual decoded output, for UI queue/render timing.
    pub decoded_at_us: u64,
}

/// Local operation counts/timings. Render calls are not physical presentation evidence.
#[derive(Clone, Debug, Default)]
pub struct StreamMetrics {
    pub captured: u64,
    pub encoded: u64,
    pub sent: u64,
    pub received: u64,
    pub decoded: u64,
    /// Decoded output replaced before the UI took it, with no render acknowledgement.
    pub superseded: u64,
    pub render_calls: u64,
    pub bytes_written: u64,
    pub last_capture_us: u64,
    pub last_encode_us: u64,
    pub last_decode_us: u64,
    pub last_write_us: u64,
    pub last_rtt_us: Option<u64>,
}

#[derive(Clone, Debug)]
pub enum RuntimeEvent {
    ListenerReady {
        address: SocketAddr,
    },
    PeerConnected {
        generation: Generation,
        role: Role,
        peer_id: String,
        peer_name: Option<String>,
    },
    PairingRequested {
        generation: Generation,
        operation: OperationId,
        peer_id: String,
        peer_name: Option<String>,
    },
    StreamReady {
        generation: Generation,
        role: Role,
        peer_id: String,
    },
    Progress {
        generation: Generation,
        role: Role,
        metrics: StreamMetrics,
    },
    Failed {
        generation: Generation,
        role: Role,
        reason: String,
    },
    Stopped {
        generation: Generation,
        role: Role,
    },
}
