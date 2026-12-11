use super::effect::SourceLifecycleEffect;
use super::types::*;

/// Deterministic single-owner source/capture lifecycle reducer.
#[derive(Debug, PartialEq, Eq)]
pub struct ScSourceLifecycle {
    pub(super) state: SourceLifecycleState,
    pub(super) last_generation: u64,
}

impl ScSourceLifecycle {
    pub const fn new() -> Self {
        Self {
            state: SourceLifecycleState::Idle,
            last_generation: 0,
        }
    }

    pub fn with_first_generation(
        first_generation: u64,
    ) -> Result<Self, SourceLifecycleConfigError> {
        let Some(last_generation) = first_generation.checked_sub(1) else {
            return Err(SourceLifecycleConfigError::InvalidFirstGeneration);
        };
        Ok(Self {
            state: SourceLifecycleState::Idle,
            last_generation,
        })
    }

    pub fn apply(&mut self, event: SourceLifecycleEvent) -> Option<SourceLifecycleEffect> {
        let effect = match event {
            SourceLifecycleEvent::StartRequested => self.start_requested(),
            SourceLifecycleEvent::StopRequested => self.stop_requested(),
            SourceLifecycleEvent::StopDrained { generation } => self.stop_drained(generation),
        };
        debug_assert!(self.invariants_hold());
        effect
    }

    pub const fn accepts_callback(&self, generation: SourceGeneration) -> bool {
        matches!(
            self.state,
            SourceLifecycleState::Running(current) if current.get() == generation.get()
                && generation.get() != 0
        )
    }

    pub const fn snapshot(&self) -> SourceLifecycleSnapshot {
        let (phase, active_generation) = match self.state {
            SourceLifecycleState::Idle => (SourceLifecyclePhase::Idle, None),
            SourceLifecycleState::Running(generation) => {
                (SourceLifecyclePhase::Running, Some(generation))
            }
            SourceLifecycleState::Stopping(generation) => {
                (SourceLifecyclePhase::Stopping, Some(generation))
            }
            SourceLifecycleState::Stopped => (SourceLifecyclePhase::Stopped, None),
        };
        SourceLifecycleSnapshot {
            state: self.state,
            phase,
            active_generation,
            last_generation: self.last_generation,
        }
    }

    pub(super) const fn invariants_hold(&self) -> bool {
        match self.state {
            SourceLifecycleState::Running(generation)
            | SourceLifecycleState::Stopping(generation) => {
                generation.get() != 0 && generation.get() == self.last_generation
            }
            SourceLifecycleState::Idle | SourceLifecycleState::Stopped => true,
        }
    }
}

impl Default for ScSourceLifecycle {
    fn default() -> Self {
        Self::new()
    }
}
