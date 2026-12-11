use super::effect::SourceLifecycleEffect;
use super::reducer::ScSourceLifecycle;
use super::types::*;

impl ScSourceLifecycle {
    pub(super) fn start_requested(&mut self) -> Option<SourceLifecycleEffect> {
        match self.state {
            SourceLifecycleState::Running(generation)
            | SourceLifecycleState::Stopping(generation) => Some(SourceLifecycleEffect::Rejected {
                reason: SourceLifecycleRejection::AlreadyRunning,
                generation: Some(generation),
            }),
            SourceLifecycleState::Idle | SourceLifecycleState::Stopped => {
                let Some(next) = self.last_generation.checked_add(1) else {
                    return Some(SourceLifecycleEffect::Rejected {
                        reason: SourceLifecycleRejection::GenerationExhausted,
                        generation: None,
                    });
                };
                if next == 0 {
                    return Some(SourceLifecycleEffect::Rejected {
                        reason: SourceLifecycleRejection::GenerationExhausted,
                        generation: None,
                    });
                }
                let generation = SourceGeneration::new(next);
                self.last_generation = next;
                self.state = SourceLifecycleState::Running(generation);
                Some(SourceLifecycleEffect::StartDrivers { generation })
            }
        }
    }

    pub(super) fn stop_requested(&mut self) -> Option<SourceLifecycleEffect> {
        match self.state {
            SourceLifecycleState::Idle => {
                self.state = SourceLifecycleState::Stopped;
                Some(SourceLifecycleEffect::Stopped { generation: None })
            }
            SourceLifecycleState::Running(generation) => {
                self.state = SourceLifecycleState::Stopping(generation);
                Some(SourceLifecycleEffect::StopDrivers { generation })
            }
            SourceLifecycleState::Stopping(_) | SourceLifecycleState::Stopped => None,
        }
    }

    pub(super) fn stop_drained(
        &mut self,
        generation: SourceGeneration,
    ) -> Option<SourceLifecycleEffect> {
        let SourceLifecycleState::Stopping(current) = self.state else {
            return None;
        };
        if generation == SourceGeneration::INVALID || generation != current {
            return None;
        }
        self.state = SourceLifecycleState::Stopped;
        Some(SourceLifecycleEffect::Stopped {
            generation: Some(generation),
        })
    }
}
