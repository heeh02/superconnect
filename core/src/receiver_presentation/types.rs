#[repr(u8)]
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum ReceiverPresentationPhase {
    Idle = 1,
    Listening = 2,
    Authenticating = 3,
    AwaitingApproval = 4,
    PreparingMedia = 5,
    AwaitingAnchor = 6,
    Streaming = 7,
    Recovering = 8,
    Degraded = 9,
    Failed = 10,
}

#[repr(u8)]
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum ReceiverControlOwnership {
    Unavailable = 0,
    Local = 1,
    Arming = 2,
    Remote = 3,
    Releasing = 4,
}

#[repr(u8)]
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum ReceiverPresentationTone {
    Neutral = 1,
    Busy = 2,
    Waiting = 3,
    Success = 4,
    Failure = 5,
}

#[repr(u8)]
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum ReceiverPresentationReason {
    None = 0,
    WirelessEndpointChanged = 1,
    ListenerRetry = 2,
    ListenerBindFailed = 3,
    DecoderBacklog = 4,
    DecoderInputFailure = 5,
    DecoderFatal = 6,
    DecoderRebuildFailed = 7,
    UdpFallback = 8,
    SessionClosed = 9,
    SessionFailed = 10,
    SoftwareVideoPath = 11,
    InputFailure = 12,
    ApprovalRejected = 13,
}

#[repr(u8)]
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum ReceiverPresentationAction {
    None = 0,
    RebindWirelessListener = 1,
    RetryListener = 2,
    RequestAnchor = 3,
    RebuildDecoderAndRequestAnchor = 4,
    FallBackToReliableTransport = 5,
    ResumeListening = 6,
}

#[repr(u8)]
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum ReceiverProjectionMode {
    Extend = 1,
    Mirror = 2,
    Primary = 3,
}

#[repr(u8)]
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum ReceiverMediaProgressPhase {
    AwaitingAnchor = 1,
    Active = 2,
    Recovering = 3,
    Fatal = 4,
}

#[repr(u8)]
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum ReceiverMediaBottleneck {
    None = 0,
    AwaitingAnchor = 1,
    DecoderSubmit = 2,
    DecoderOutput = 3,
    RenderCalled = 4,
    Presented = 5,
    Fatal = 6,
}

#[repr(u8)]
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum ReceiverMediaFatalReason {
    None = 0,
    Decoder = 1,
    Renderer = 2,
    Surface = 3,
    Internal = 4,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct ReceiverPresentationConfig {
    pub input_return_supported: bool,
    pub initial_control: ReceiverControlOwnership,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum ReceiverPresentationConfigError {
    UnsupportedInitialControl,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum ReceiverPresentationEvent {
    ListenerStarting,
    ListenerListening,
    ListenerRebinding {
        reason: ReceiverPresentationReason,
        another_route_ready: bool,
    },
    ListenerRetryScheduled {
        delay_ms: u32,
        another_route_ready: bool,
    },
    ListenerFailed,
    AdmissionAccepted {
        generation: u64,
    },
    AdmissionAwaitingApproval {
        generation: u64,
    },
    AdmissionAuthenticated {
        generation: u64,
    },
    AdmissionRejected {
        generation: u64,
    },
    CapabilityCommitted {
        generation: u64,
        projection: ReceiverProjectionMode,
    },
    SessionReady {
        generation: u64,
    },
    SessionClosed {
        generation: u64,
    },
    SessionFailed {
        generation: u64,
    },
    MediaConfigured {
        generation: u64,
        width: u32,
        height: u32,
    },
    MediaAwaitingAnchor {
        generation: u64,
        reason: ReceiverPresentationReason,
    },
    MediaAnchorDecoded {
        generation: u64,
    },
    MediaAnchorPresented {
        generation: u64,
    },
    MediaRecoveryStarted {
        generation: u64,
        reason: ReceiverPresentationReason,
    },
    MediaHealthy {
        generation: u64,
        zero_copy: bool,
    },
    MediaDegraded {
        generation: u64,
        reason: ReceiverPresentationReason,
    },
    MediaFailed {
        generation: u64,
        reason: ReceiverPresentationReason,
    },
    MediaProgress {
        generation: u64,
        revision: u64,
        phase: ReceiverMediaProgressPhase,
        bottleneck: ReceiverMediaBottleneck,
        fatal_reason: ReceiverMediaFatalReason,
    },
    InputLocal {
        generation: u64,
    },
    InputArming {
        generation: u64,
    },
    InputRemote {
        generation: u64,
    },
    InputReleasing {
        generation: u64,
    },
    InputUnavailable {
        generation: u64,
    },
    InputFailed {
        generation: u64,
    },
}

impl ReceiverPresentationEvent {
    pub const fn generation(self) -> Option<u64> {
        match self {
            Self::ListenerStarting
            | Self::ListenerListening
            | Self::ListenerRebinding { .. }
            | Self::ListenerRetryScheduled { .. }
            | Self::ListenerFailed => None,
            Self::AdmissionAccepted { generation }
            | Self::AdmissionAwaitingApproval { generation }
            | Self::AdmissionAuthenticated { generation }
            | Self::AdmissionRejected { generation }
            | Self::CapabilityCommitted { generation, .. }
            | Self::SessionReady { generation }
            | Self::SessionClosed { generation }
            | Self::SessionFailed { generation }
            | Self::MediaConfigured { generation, .. }
            | Self::MediaAwaitingAnchor { generation, .. }
            | Self::MediaAnchorDecoded { generation }
            | Self::MediaAnchorPresented { generation }
            | Self::MediaRecoveryStarted { generation, .. }
            | Self::MediaHealthy { generation, .. }
            | Self::MediaDegraded { generation, .. }
            | Self::MediaFailed { generation, .. }
            | Self::MediaProgress { generation, .. }
            | Self::InputLocal { generation }
            | Self::InputArming { generation }
            | Self::InputRemote { generation }
            | Self::InputReleasing { generation }
            | Self::InputUnavailable { generation }
            | Self::InputFailed { generation } => Some(generation),
        }
    }
}

#[repr(u8)]
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum ReceiverPresentationRejection {
    None = 0,
    InvalidGeneration = 1,
    StaleGeneration = 2,
    ActiveOwner = 3,
    UnsupportedInput = 4,
    InvalidMediaFact = 5,
    StaleProgressRevision = 6,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct ReceiverPresentationSnapshot {
    pub phase: ReceiverPresentationPhase,
    pub control: ReceiverControlOwnership,
    pub tone: ReceiverPresentationTone,
    pub reason: ReceiverPresentationReason,
    pub action: ReceiverPresentationAction,
    pub notice_reason: ReceiverPresentationReason,
    pub notice_action: ReceiverPresentationAction,
    pub projection: ReceiverProjectionMode,
    pub media_progress_phase: ReceiverMediaProgressPhase,
    pub media_bottleneck: ReceiverMediaBottleneck,
    pub media_fatal_reason: ReceiverMediaFatalReason,
    pub generation: u64,
    pub progress_revision: u64,
    pub video_width: u32,
    pub video_height: u32,
    pub retry_delay_ms: u32,
    pub listener_ready: bool,
    pub anchor_decoded: bool,
    pub anchor_presented: bool,
    pub shows_video: bool,
    pub output_path_known: bool,
    pub software_video_path: bool,
    pub input_return_supported: bool,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct ReceiverPresentationUpdate {
    pub accepted: bool,
    pub changed: bool,
    pub rejection: ReceiverPresentationRejection,
    pub snapshot: ReceiverPresentationSnapshot,
}
