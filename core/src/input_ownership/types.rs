pub use crate::session_generation::SessionGeneration;

pub const MAX_INPUT_OWNERSHIP_EFFECTS: usize = 4;

macro_rules! nonzero_id {
    ($name:ident) => {
        #[repr(transparent)]
        #[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord, Hash)]
        pub struct $name(pub(super) u64);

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

nonzero_id!(InputSequence);
nonzero_id!(DriverOperationId);
nonzero_id!(RemoteResetId);

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum InputOwnershipConfigError {
    InvalidFirstActionId,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct InputOwnershipConfig {
    first_action_id: u64,
}

impl InputOwnershipConfig {
    pub const fn new(first_action_id: u64) -> Result<Self, InputOwnershipConfigError> {
        if first_action_id == 0 {
            Err(InputOwnershipConfigError::InvalidFirstActionId)
        } else {
            Ok(Self { first_action_id })
        }
    }

    pub const fn first_action_id(self) -> u64 {
        self.first_action_id
    }
}

impl Default for InputOwnershipConfig {
    fn default() -> Self {
        Self { first_action_id: 1 }
    }
}

#[repr(u8)]
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum InputOwnershipState {
    Local = 0,
    Arming = 1,
    Remote = 2,
    Releasing = 3,
}

#[repr(u8)]
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum InputKind {
    Key = 1,
    Pointer = 2,
}

/// Result of the local transport's attempt to settle a reset send.
///
/// This is deliberately not a peer acknowledgement. Either outcome closes the
/// local reset obligation; `TransportUnavailable` is expected after disconnect.
#[repr(u8)]
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum ResetSendOutcome {
    Sent = 1,
    TransportUnavailable = 2,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum InputOwnershipEvent {
    Begin {
        generation: SessionGeneration,
    },
    DriverReady {
        generation: SessionGeneration,
        driver_id: DriverOperationId,
    },
    DriverFailed {
        generation: SessionGeneration,
        driver_id: DriverOperationId,
    },
    InputKeyOrPointer {
        generation: SessionGeneration,
        sequence: InputSequence,
        kind: InputKind,
    },
    EscapeGesture {
        generation: SessionGeneration,
    },
    ReleaseRequested {
        generation: SessionGeneration,
    },
    ConnectionLost {
        generation: SessionGeneration,
    },
    DriverReleased {
        generation: SessionGeneration,
        driver_id: DriverOperationId,
    },
    ResetSendSettled {
        generation: SessionGeneration,
        reset_id: RemoteResetId,
        outcome: ResetSendOutcome,
    },
}

impl InputOwnershipEvent {
    pub(super) const fn generation(self) -> SessionGeneration {
        match self {
            Self::Begin { generation }
            | Self::DriverReady { generation, .. }
            | Self::DriverFailed { generation, .. }
            | Self::InputKeyOrPointer { generation, .. }
            | Self::EscapeGesture { generation }
            | Self::ReleaseRequested { generation }
            | Self::ConnectionLost { generation }
            | Self::DriverReleased { generation, .. }
            | Self::ResetSendSettled { generation, .. } => generation,
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum InputOwnershipFatalReason {
    DriverFailed,
    ActionIdExhausted,
    InputSequenceExhausted,
}
