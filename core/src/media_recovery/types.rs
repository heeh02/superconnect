use super::{SourceFrameId, StreamGeneration};

pub const MAX_ANCHOR_ATTEMPTS: u8 = 8;

macro_rules! nonzero_id {
    ($name:ident) => {
        #[repr(transparent)]
        #[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord, Hash)]
        pub struct $name(u64);

        impl $name {
            pub const fn new(value: u64) -> Option<Self> {
                if value == 0 {
                    None
                } else {
                    Some(Self(value))
                }
            }

            pub const fn get(self) -> u64 {
                self.0
            }
        }
    };
}

nonzero_id!(RecoveryId);
nonzero_id!(RecoveryTimerId);

#[repr(u8)]
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum AnchorBarrier {
    ReceiverAcceptance = 1,
    ReceiverOutput = 2,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum MediaRecoveryConfigError {
    InvalidAttemptLimit,
    InvalidRecoveryIdSeed,
    InvalidTimerIdSeed,
    InvalidStreamGeneration,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct MediaRecoveryConfig {
    barrier: AnchorBarrier,
    pub(super) max_attempts: u8,
    pub(super) first_recovery_id: u64,
    pub(super) first_timer_id: u64,
}

impl MediaRecoveryConfig {
    pub const fn new(
        barrier: AnchorBarrier,
        max_attempts: u8,
        first_recovery_id: u64,
        first_timer_id: u64,
    ) -> Result<Self, MediaRecoveryConfigError> {
        if max_attempts == 0 || max_attempts > MAX_ANCHOR_ATTEMPTS {
            return Err(MediaRecoveryConfigError::InvalidAttemptLimit);
        }
        if first_recovery_id == 0 {
            return Err(MediaRecoveryConfigError::InvalidRecoveryIdSeed);
        }
        if first_timer_id == 0 {
            return Err(MediaRecoveryConfigError::InvalidTimerIdSeed);
        }
        Ok(Self {
            barrier,
            max_attempts,
            first_recovery_id,
            first_timer_id,
        })
    }

    pub const fn barrier(self) -> AnchorBarrier {
        self.barrier
    }

    pub const fn max_attempts(self) -> u8 {
        self.max_attempts
    }
}

impl Default for MediaRecoveryConfig {
    fn default() -> Self {
        Self {
            barrier: AnchorBarrier::ReceiverAcceptance,
            max_attempts: 3,
            first_recovery_id: 1,
            first_timer_id: 1,
        }
    }
}

#[repr(u8)]
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum MediaRecoveryState {
    Active = 1,
    AnchorRequested = 2,
    AwaitingLocalSubmission = 3,
    AwaitingReceiverAcceptance = 4,
    AwaitingAnchorOutput = 5,
    FallbackReliable = 6,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum MediaRecoveryFallbackReason {
    AttemptsExhausted,
    IdentifierExhausted,
    RouteUnavailable,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum MediaRecoveryEvent {
    LossDetected {
        generation: StreamGeneration,
    },
    AnchorPrepared {
        generation: StreamGeneration,
        recovery_id: RecoveryId,
        source_frame_id: SourceFrameId,
    },
    LocalSubmitted {
        generation: StreamGeneration,
        recovery_id: RecoveryId,
        source_frame_id: SourceFrameId,
    },
    ReceiverAccepted {
        generation: StreamGeneration,
        recovery_id: RecoveryId,
        source_frame_id: SourceFrameId,
    },
    ReceiverOutput {
        generation: StreamGeneration,
        recovery_id: RecoveryId,
        source_frame_id: SourceFrameId,
    },
    Timeout {
        generation: StreamGeneration,
        recovery_id: RecoveryId,
        timer_id: RecoveryTimerId,
    },
    StreamGenerationChanged {
        generation: StreamGeneration,
    },
    RouteUnavailable {
        generation: StreamGeneration,
    },
}

impl MediaRecoveryEvent {
    pub(super) const fn generation(self) -> StreamGeneration {
        match self {
            Self::LossDetected { generation }
            | Self::AnchorPrepared { generation, .. }
            | Self::LocalSubmitted { generation, .. }
            | Self::ReceiverAccepted { generation, .. }
            | Self::ReceiverOutput { generation, .. }
            | Self::Timeout { generation, .. }
            | Self::StreamGenerationChanged { generation }
            | Self::RouteUnavailable { generation } => generation,
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(super) struct RecoveryTransaction {
    pub(super) generation: StreamGeneration,
    pub(super) recovery_id: RecoveryId,
    pub(super) attempt: u8,
    pub(super) timer_id: RecoveryTimerId,
    pub(super) source_frame_id: Option<SourceFrameId>,
    pub(super) highest_source_frame_id: Option<SourceFrameId>,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(super) enum RecoveryPhase {
    Active,
    AnchorRequested(RecoveryTransaction),
    AwaitingLocalSubmission(RecoveryTransaction),
    AwaitingReceiverAcceptance(RecoveryTransaction),
    AwaitingAnchorOutput(RecoveryTransaction),
    FallbackReliable,
}

impl RecoveryPhase {
    pub(super) const fn transaction(self) -> Option<RecoveryTransaction> {
        match self {
            Self::AnchorRequested(transaction)
            | Self::AwaitingLocalSubmission(transaction)
            | Self::AwaitingReceiverAcceptance(transaction)
            | Self::AwaitingAnchorOutput(transaction) => Some(transaction),
            Self::Active | Self::FallbackReliable => None,
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct MediaRecoverySnapshot {
    pub state: MediaRecoveryState,
    pub generation: StreamGeneration,
    pub recovery_id: Option<RecoveryId>,
    pub source_frame_id: Option<SourceFrameId>,
    pub timer_id: Option<RecoveryTimerId>,
    pub attempt: Option<u8>,
    pub auxiliary_active: bool,
}
