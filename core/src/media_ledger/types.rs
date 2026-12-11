pub const MAX_PENDING_AUS: usize = 256;
pub(super) const DROP_REASON_COUNT: usize = 12;

macro_rules! scalar_id {
    ($name:ident) => {
        #[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord, Hash)]
        pub struct $name(u64);

        impl $name {
            pub const INVALID: Self = Self(0);

            pub const fn new(value: u64) -> Self {
                Self(value)
            }

            pub const fn get(self) -> u64 {
                self.0
            }
        }
    };
}

scalar_id!(AuToken);
scalar_id!(StreamGeneration);
scalar_id!(SourceFrameId);

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct EncodedAuFact {
    pub stream_generation: StreamGeneration,
    pub source_frame_id: SourceFrameId,
    pub encoded_bytes: u64,
    pub encoded_at: u64,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum DropReason {
    DeadlineMissed,
    Backpressure,
    InvalidAccessUnit,
    RouteUnavailable,
    StaleProducer,
    Superseded,
    Policy,
    LedgerCapacity,
    SessionReset,
    Reconfigured,
    Disconnected,
    IdentifierExhausted,
}

impl DropReason {
    pub(super) const fn index(self) -> usize {
        match self {
            Self::DeadlineMissed => 0,
            Self::Backpressure => 1,
            Self::InvalidAccessUnit => 2,
            Self::RouteUnavailable => 3,
            Self::StaleProducer => 4,
            Self::Superseded => 5,
            Self::Policy => 6,
            Self::LedgerCapacity => 7,
            Self::SessionReset => 8,
            Self::Reconfigured => 9,
            Self::Disconnected => 10,
            Self::IdentifierExhausted => 11,
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum AuTerminal {
    ReliableSubmitted,
    AuxiliarySubmitted,
    Dropped(DropReason),
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum GenerationChange {
    SessionReset,
    Reconfigured,
    Disconnected,
}

impl GenerationChange {
    pub(super) const fn drop_reason(self) -> DropReason {
        match self {
            Self::SessionReset => DropReason::SessionReset,
            Self::Reconfigured => DropReason::Reconfigured,
            Self::Disconnected => DropReason::Disconnected,
        }
    }

    pub(super) const fn leaves_active(self) -> bool {
        !matches!(self, Self::Disconnected)
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum MediaLedgerEvent {
    Encoded(EncodedAuFact),
    Terminal {
        generation: StreamGeneration,
        token: AuToken,
        terminal: AuTerminal,
    },
    GenerationChanged {
        generation: StreamGeneration,
        cause: GenerationChange,
    },
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum MediaLedgerOutcome {
    EncodedPending {
        token: AuToken,
    },
    EncodedDropped {
        token: Option<AuToken>,
        reason: DropReason,
    },
    TerminalRecorded {
        token: AuToken,
        terminal: AuTerminal,
    },
    GenerationAdvanced {
        previous: StreamGeneration,
        current: StreamGeneration,
        dropped_pending: u64,
        reason: DropReason,
    },
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum MediaLedgerError {
    StaleGeneration {
        expected: StreamGeneration,
        received: StreamGeneration,
    },
    UnknownToken {
        token: AuToken,
    },
    DuplicateTerminal {
        token: AuToken,
    },
    InactiveGeneration {
        generation: StreamGeneration,
    },
    CounterExhausted,
    LedgerFaulted,
    InternalCapacityInvariant,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum MediaLedgerConfigError {
    ZeroPendingCapacity,
    PendingCapacityTooLarge { requested: usize, maximum: usize },
    InvalidStreamGeneration,
    InvalidTokenSeed,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct MediaLedgerConfig {
    max_pending: usize,
}

impl MediaLedgerConfig {
    pub fn new(max_pending: usize) -> Result<Self, MediaLedgerConfigError> {
        if max_pending == 0 {
            return Err(MediaLedgerConfigError::ZeroPendingCapacity);
        }
        if max_pending > MAX_PENDING_AUS {
            return Err(MediaLedgerConfigError::PendingCapacityTooLarge {
                requested: max_pending,
                maximum: MAX_PENDING_AUS,
            });
        }
        Ok(Self { max_pending })
    }

    pub const fn max_pending(self) -> usize {
        self.max_pending
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct MediaLedgerSnapshot {
    pub stream_generation: StreamGeneration,
    pub active: bool,
    pub encoded: u64,
    pub reliable_submitted: u64,
    pub auxiliary_submitted: u64,
    pub dropped: u64,
    pub pending: u64,
    pub oldest_pending_encoded_at: Option<u64>,
    pub faulted: bool,
}

impl MediaLedgerSnapshot {
    pub fn is_conserved(self) -> bool {
        u128::from(self.encoded)
            == u128::from(self.reliable_submitted)
                + u128::from(self.auxiliary_submitted)
                + u128::from(self.dropped)
                + u128::from(self.pending)
    }

    pub const fn is_quiescent(self) -> bool {
        self.pending == 0
    }
}
