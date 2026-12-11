use super::types::{SourceGeneration, SourceLifecycleRejection};

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum SourceLifecycleEffect {
    StartDrivers {
        generation: SourceGeneration,
    },
    StopDrivers {
        generation: SourceGeneration,
    },
    Stopped {
        generation: Option<SourceGeneration>,
    },
    Rejected {
        reason: SourceLifecycleRejection,
        generation: Option<SourceGeneration>,
    },
}
