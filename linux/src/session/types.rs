use superconnect_core::capability::MediaRole;
use superconnect_core::control_envelope::ControlCapsUpdateV1;
use superconnect_core::media_recovery::{KeyframeRequestReasonV1, VideoConfigWireV1};
use superconnect_core::receiver_progress::ReceiverProgressWireV1;
use superconnect_core::session::{
    OperationId, SessionFatalReason, SessionGeneration, SessionSide, TimerToken,
};
use superconnect_core::wire::VideoFrameMeta;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Role {
    Source,
    Receiver,
}

impl Role {
    pub const fn media_role(self) -> MediaRole {
        match self {
            Self::Source => MediaRole::Host,
            Self::Receiver => MediaRole::Receiver,
        }
    }
    pub const fn side(self) -> SessionSide {
        match self {
            Self::Source => SessionSide::Initiator,
            Self::Receiver => SessionSide::Responder,
        }
    }
    pub const fn peer(self) -> Self {
        match self {
            Self::Source => Self::Receiver,
            Self::Receiver => Self::Source,
        }
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct DriverConfig {
    pub generation: SessionGeneration,
    pub role: Role,
    pub first_operation_id: u64,
    pub device_name: String,
}

impl DriverConfig {
    pub fn new(generation: u64, role: Role) -> Result<Self, DriverError> {
        if generation == 0 {
            return Err(DriverError::InvalidConfiguration);
        }
        Ok(Self {
            generation: SessionGeneration::new(generation),
            role,
            first_operation_id: 1,
            device_name: "WSL development".to_owned(),
        })
    }

    pub fn with_device_name(mut self, name: impl Into<String>) -> Result<Self, DriverError> {
        let name = name.into();
        if name.is_empty() || name.len() > 128 || name.chars().any(char::is_control) {
            return Err(DriverError::InvalidConfiguration);
        }
        self.device_name = name;
        Ok(self)
    }

    pub fn with_first_operation_id(mut self, value: u64) -> Result<Self, DriverError> {
        if value == 0 {
            return Err(DriverError::InvalidConfiguration);
        }
        self.first_operation_id = value;
        Ok(self)
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct PeerInfo {
    pub peer_id: String,
    pub platform: Option<String>,
    pub device_name: Option<String>,
    pub role: Role,
}

#[derive(Clone, Debug, PartialEq)]
pub enum UiEvent {
    PeerDiscovered(PeerInfo),
    PairingRequested {
        generation: SessionGeneration,
        operation: OperationId,
        peer_id: String,
        device_name: Option<String>,
    },
    ArmHandshakeTimer {
        generation: SessionGeneration,
        token: TimerToken,
        timeout_ms: u64,
    },
    CancelHandshakeTimer {
        generation: SessionGeneration,
        token: TimerToken,
    },
    ArmAdmissionTimer {
        owner: u64,
        token: u64,
        timeout_ms: u64,
    },
    CancelAdmissionTimer {
        owner: u64,
        token: u64,
    },
    Ready {
        peer_id: String,
    },
    Streaming,
    VideoConfig(VideoConfigWireV1),
    PeerCapabilitiesUpdated(ControlCapsUpdateV1),
    ReceiverProgress(ReceiverProgressWireV1),
    Video {
        meta: VideoFrameMeta,
        annex_b: Vec<u8>,
    },
    KeyframeRequested(KeyframeRequestReasonV1),
    Pong {
        sequence: u64,
        t0: Option<u64>,
        t1: Option<u64>,
        t2: Option<u64>,
    },
    PeerBye,
    CloseTransport,
    Closed,
    Fatal(SessionFatalReason),
    AdmissionRejected {
        busy: bool,
    },
    Error(DriverError),
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum DriverError {
    InvalidConfiguration,
    AlreadyStarted,
    NotStarted,
    StaleApproval,
    StaleGeneration,
    WrongRole,
    WrongPhase,
    MalformedPeerMessage,
    CoreRejected,
    ArtifactCapacity,
    AdmissionUnavailable,
    TransportWrite,
}

#[derive(Debug, Default)]
pub struct DriverOutput {
    pub events: Vec<UiEvent>,
    /// True means this call consumed one complete inbound frame. Call receive(&[])
    /// to process any next coalesced frame only after handling these events.
    pub inbound_frame_processed: bool,
    pub error: Option<DriverError>,
}
