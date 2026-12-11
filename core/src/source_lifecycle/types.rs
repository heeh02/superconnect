pub const MAX_SOURCE_LIFECYCLE_EFFECTS_PER_EVENT: usize = 1;

#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord, Hash)]
pub struct SourceGeneration(u64);

impl SourceGeneration {
    pub const INVALID: Self = Self(0);

    pub const fn new(value: u64) -> Self {
        Self(value)
    }

    pub const fn get(self) -> u64 {
        self.0
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum SourceLifecycleState {
    Idle,
    Running(SourceGeneration),
    Stopping(SourceGeneration),
    Stopped,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum SourceLifecyclePhase {
    Idle,
    Running,
    Stopping,
    Stopped,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum SourceLifecycleRejection {
    AlreadyRunning,
    GenerationExhausted,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum SourceLifecycleEvent {
    StartRequested,
    StopRequested,
    StopDrained { generation: SourceGeneration },
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum SourceLifecycleConfigError {
    InvalidFirstGeneration,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct SourceLifecycleSnapshot {
    pub state: SourceLifecycleState,
    pub phase: SourceLifecyclePhase,
    pub active_generation: Option<SourceGeneration>,
    pub last_generation: u64,
}
