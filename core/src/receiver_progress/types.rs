use super::{SessionGeneration, SourceFrameId};

pub const MAX_TRACKED_RECEIVER_FRAMES: usize = 64;
pub const RECEIVER_STAGE_COUNT: usize = 5;
pub const RECEIVER_TRANSITION_COUNT: usize = RECEIVER_STAGE_COUNT - 1;
pub const RECEIVER_IGNORE_REASON_COUNT: usize = 9;

#[repr(u8)]
#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord)]
pub enum ReceiverStage {
    ReceiverComplete = 1,
    DecoderSubmit = 2,
    DecoderOutput = 3,
    RenderCalled = 4,
    Presented = 5,
}

impl ReceiverStage {
    pub const fn index(self) -> usize {
        self as usize - 1
    }
}

#[repr(u8)]
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum ReceiverProgressPhase {
    AwaitingAnchor = 1,
    Active = 2,
    Recovering = 3,
    Fatal = 4,
}

#[repr(u8)]
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum ReceiverFatalReason {
    Decoder = 1,
    Renderer = 2,
    Surface = 3,
    Internal = 4,
}

#[repr(u8)]
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum ReceiverProgressIgnoreReason {
    StaleGeneration = 1,
    Duplicate = 2,
    OutOfOrder = 3,
    Capacity = 4,
    InvalidFact = 5,
    TimestampRegression = 6,
    StaleFrame = 7,
    AwaitingAnchor = 8,
    Fatal = 9,
}

impl ReceiverProgressIgnoreReason {
    pub const fn index(self) -> usize {
        self as usize - 1
    }
}

#[repr(u8)]
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum ReceiverBottleneckStage {
    None = 0,
    AwaitingAnchor = 1,
    DecoderSubmit = 2,
    DecoderOutput = 3,
    RenderCalled = 4,
    Presented = 5,
    Fatal = 6,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum ReceiverProgressConfigError {
    ZeroTrackedCapacity,
    TrackedCapacityTooLarge { requested: usize, maximum: usize },
    InvalidSessionGeneration,
    InvalidTimestamp,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct ReceiverProgressConfig {
    pub(super) max_tracked_frames: usize,
}

impl ReceiverProgressConfig {
    pub const fn new(max_tracked_frames: usize) -> Result<Self, ReceiverProgressConfigError> {
        if max_tracked_frames == 0 {
            return Err(ReceiverProgressConfigError::ZeroTrackedCapacity);
        }
        if max_tracked_frames > MAX_TRACKED_RECEIVER_FRAMES {
            return Err(ReceiverProgressConfigError::TrackedCapacityTooLarge {
                requested: max_tracked_frames,
                maximum: MAX_TRACKED_RECEIVER_FRAMES,
            });
        }
        Ok(Self { max_tracked_frames })
    }

    pub const fn max_tracked_frames(self) -> usize {
        self.max_tracked_frames
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum ReceiverProgressEvent {
    ReceiverComplete {
        generation: SessionGeneration,
        source_frame_id: SourceFrameId,
        observed_at_us: u64,
        anchor: bool,
    },
    DecoderSubmit {
        generation: SessionGeneration,
        source_frame_id: SourceFrameId,
        observed_at_us: u64,
    },
    DecoderOutput {
        generation: SessionGeneration,
        source_frame_id: SourceFrameId,
        observed_at_us: u64,
    },
    RenderCalled {
        generation: SessionGeneration,
        source_frame_id: SourceFrameId,
        observed_at_us: u64,
    },
    Presented {
        generation: SessionGeneration,
        source_frame_id: SourceFrameId,
        observed_at_us: u64,
    },
    /// The platform has no trustworthy presentation callback for this frame
    /// and explicitly ends observation after RenderCalled. This retires bounded
    /// tracking state without claiming that Presented occurred.
    ObservationEnded {
        generation: SessionGeneration,
        source_frame_id: SourceFrameId,
        observed_at_us: u64,
    },
    AwaitingAnchor {
        generation: SessionGeneration,
        observed_at_us: u64,
    },
    RecoveryStarted {
        generation: SessionGeneration,
        observed_at_us: u64,
    },
    Fatal {
        generation: SessionGeneration,
        observed_at_us: u64,
        reason: ReceiverFatalReason,
    },
    Reset {
        generation: SessionGeneration,
        observed_at_us: u64,
    },
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum ReceiverProgressEffect {
    StageRecorded {
        stage: ReceiverStage,
        source_frame_id: SourceFrameId,
        tracked: bool,
        anchor_activated: bool,
    },
    PhaseChanged {
        previous: ReceiverProgressPhase,
        current: ReceiverProgressPhase,
        generation: SessionGeneration,
        flushed_frames: u64,
    },
    FatalLatched {
        previous: ReceiverProgressPhase,
        generation: SessionGeneration,
        reason: ReceiverFatalReason,
        flushed_frames: u64,
    },
    ObservationEnded {
        source_frame_id: SourceFrameId,
    },
    Ignored {
        reason: ReceiverProgressIgnoreReason,
        stage: Option<ReceiverStage>,
        source_frame_id: Option<SourceFrameId>,
    },
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct ReceiverBottleneck {
    pub stage: ReceiverBottleneckStage,
    pub source_frame_id: Option<SourceFrameId>,
    pub since_us: u64,
    pub age_us: u64,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct ReceiverProgressSnapshot {
    pub phase: ReceiverProgressPhase,
    pub fatal_reason: Option<ReceiverFatalReason>,
    pub session_generation: SessionGeneration,
    pub phase_since_us: u64,
    pub phase_age_us: u64,
    pub latest_event_at_us: u64,
    pub tracked_frames: usize,
    pub in_flight_frames: usize,
    pub stage_counts: [u64; RECEIVER_STAGE_COUNT],
    pub latest_source_frame_ids: [SourceFrameId; RECEIVER_STAGE_COUNT],
    pub latest_observed_at_us: [u64; RECEIVER_STAGE_COUNT],
    pub last_stage_latency_us: [u64; RECEIVER_TRANSITION_COUNT],
    pub max_stage_latency_us: [u64; RECEIVER_TRANSITION_COUNT],
    pub ignored_counts: [u64; RECEIVER_IGNORE_REASON_COUNT],
    pub reset_count: u64,
    pub recovery_count: u64,
    pub fatal_count: u64,
    pub bottleneck: ReceiverBottleneck,
}
