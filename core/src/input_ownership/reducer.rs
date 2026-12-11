use super::{
    DriverOperationId, InputKind, InputOwnershipConfig, InputOwnershipEffect,
    InputOwnershipEffects, InputOwnershipEvent, InputOwnershipFatalReason, InputOwnershipState,
    InputSequence, RemoteResetId, SessionGeneration,
};

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
struct ActiveSession {
    generation: SessionGeneration,
    driver_id: DriverOperationId,
    reset_id: RemoteResetId,
    last_input_sequence: Option<InputSequence>,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
struct ReleasingSession {
    session: ActiveSession,
    reset_required: bool,
    reset_send_settled: bool,
    driver_released: bool,
}

impl ReleasingSession {
    const fn complete(self) -> bool {
        self.driver_released && (!self.reset_required || self.reset_send_settled)
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum InputOwnershipPhase {
    Local,
    Arming(ActiveSession),
    Remote(ActiveSession),
    Releasing(ReleasingSession),
}

/// Single-owner, platform-neutral input ownership reducer.
///
/// The handle intentionally implements neither `Clone` nor `Copy`: forking it
/// would allow the same session generation to emit cleanup effects twice.
#[derive(Debug, PartialEq, Eq)]
pub struct ScInputOwnership {
    phase: InputOwnershipPhase,
    last_generation: u64,
    next_action_id: u64,
    action_exhaustion_reported: bool,
}

impl ScInputOwnership {
    pub const fn new(config: InputOwnershipConfig) -> Self {
        Self {
            phase: InputOwnershipPhase::Local,
            last_generation: 0,
            next_action_id: config.first_action_id(),
            action_exhaustion_reported: false,
        }
    }

    pub fn apply(&mut self, event: InputOwnershipEvent) -> InputOwnershipEffects {
        if event.generation() == SessionGeneration::INVALID {
            return InputOwnershipEffects::empty();
        }
        if let InputOwnershipEvent::Begin { generation } = event {
            return self.begin(generation);
        }
        let Some(active_generation) = self.active_generation() else {
            return InputOwnershipEffects::empty();
        };
        if event.generation() != active_generation {
            return InputOwnershipEffects::empty();
        }

        match self.phase {
            InputOwnershipPhase::Local => InputOwnershipEffects::empty(),
            InputOwnershipPhase::Arming(session) => self.apply_arming(session, event),
            InputOwnershipPhase::Remote(session) => self.apply_remote(session, event),
            InputOwnershipPhase::Releasing(releasing) => self.apply_releasing(releasing, event),
        }
    }

    pub const fn state(&self) -> InputOwnershipState {
        match self.phase {
            InputOwnershipPhase::Local => InputOwnershipState::Local,
            InputOwnershipPhase::Arming(_) => InputOwnershipState::Arming,
            InputOwnershipPhase::Remote(_) => InputOwnershipState::Remote,
            InputOwnershipPhase::Releasing(_) => InputOwnershipState::Releasing,
        }
    }

    pub const fn active_generation(&self) -> Option<SessionGeneration> {
        match self.phase {
            InputOwnershipPhase::Local => None,
            InputOwnershipPhase::Arming(session) | InputOwnershipPhase::Remote(session) => {
                Some(session.generation)
            }
            InputOwnershipPhase::Releasing(releasing) => Some(releasing.session.generation),
        }
    }

    pub const fn invariants_hold(&self) -> bool {
        match self.phase {
            InputOwnershipPhase::Local => self.active_generation().is_none(),
            InputOwnershipPhase::Arming(session) | InputOwnershipPhase::Remote(session) => {
                session.generation.get() == self.last_generation
                    && session.driver_id.get() != 0
                    && session.reset_id.get() != 0
            }
            InputOwnershipPhase::Releasing(releasing) => {
                releasing.session.generation.get() == self.last_generation
                    && releasing.session.driver_id.get() != 0
                    && releasing.session.reset_id.get() != 0
                    && (releasing.reset_required || releasing.reset_send_settled)
            }
        }
    }

    fn begin(&mut self, generation: SessionGeneration) -> InputOwnershipEffects {
        if !matches!(self.phase, InputOwnershipPhase::Local) {
            return InputOwnershipEffects::empty();
        }
        if generation.get() <= self.last_generation {
            return InputOwnershipEffects::empty();
        }
        let Some((driver_id, reset_id)) = self.reserve_session_ids() else {
            if self.action_exhaustion_reported {
                return InputOwnershipEffects::empty();
            }
            self.action_exhaustion_reported = true;
            return InputOwnershipEffects::one(InputOwnershipEffect::Fatal {
                generation: Some(generation),
                reason: InputOwnershipFatalReason::ActionIdExhausted,
            });
        };
        let session = ActiveSession {
            generation,
            driver_id,
            reset_id,
            last_input_sequence: None,
        };
        self.last_generation = generation.get();
        self.phase = InputOwnershipPhase::Arming(session);
        InputOwnershipEffects::two(
            InputOwnershipEffect::InstallDriver {
                generation,
                driver_id,
            },
            InputOwnershipEffect::OwnershipChanged {
                generation,
                state: InputOwnershipState::Arming,
            },
        )
    }

    fn apply_arming(
        &mut self,
        session: ActiveSession,
        event: InputOwnershipEvent,
    ) -> InputOwnershipEffects {
        match event {
            InputOwnershipEvent::DriverReady { driver_id, .. }
                if driver_id == session.driver_id =>
            {
                self.phase = InputOwnershipPhase::Remote(session);
                InputOwnershipEffects::one(InputOwnershipEffect::OwnershipChanged {
                    generation: session.generation,
                    state: InputOwnershipState::Remote,
                })
            }
            InputOwnershipEvent::DriverFailed { driver_id, .. }
                if driver_id == session.driver_id =>
            {
                self.start_release(
                    session,
                    false,
                    true,
                    Some(InputOwnershipFatalReason::DriverFailed),
                )
            }
            InputOwnershipEvent::ReleaseRequested { .. }
            | InputOwnershipEvent::ConnectionLost { .. } => {
                self.start_release(session, false, true, None)
            }
            _ => InputOwnershipEffects::empty(),
        }
    }

    fn apply_remote(
        &mut self,
        session: ActiveSession,
        event: InputOwnershipEvent,
    ) -> InputOwnershipEffects {
        match event {
            InputOwnershipEvent::DriverReady { driver_id, .. }
                if driver_id == session.driver_id =>
            {
                InputOwnershipEffects::empty()
            }
            InputOwnershipEvent::DriverFailed { driver_id, .. }
                if driver_id == session.driver_id =>
            {
                self.start_release(
                    session,
                    true,
                    false,
                    Some(InputOwnershipFatalReason::DriverFailed),
                )
            }
            InputOwnershipEvent::InputKeyOrPointer { sequence, kind, .. } => {
                self.forward_input(session, sequence, kind)
            }
            InputOwnershipEvent::EscapeGesture { .. }
            | InputOwnershipEvent::ReleaseRequested { .. } => {
                self.start_release(session, true, false, None)
            }
            InputOwnershipEvent::ConnectionLost { .. } => {
                self.start_release(session, true, true, None)
            }
            _ => InputOwnershipEffects::empty(),
        }
    }

    fn apply_releasing(
        &mut self,
        mut releasing: ReleasingSession,
        event: InputOwnershipEvent,
    ) -> InputOwnershipEffects {
        match event {
            InputOwnershipEvent::DriverReleased { driver_id, .. }
                if driver_id == releasing.session.driver_id =>
            {
                if releasing.driver_released {
                    return InputOwnershipEffects::empty();
                }
                releasing.driver_released = true;
            }
            InputOwnershipEvent::ResetSendSettled { reset_id, .. }
                if releasing.reset_required && reset_id == releasing.session.reset_id =>
            {
                if releasing.reset_send_settled {
                    return InputOwnershipEffects::empty();
                }
                releasing.reset_send_settled = true;
            }
            _ => return InputOwnershipEffects::empty(),
        }

        if releasing.complete() {
            let generation = releasing.session.generation;
            self.phase = InputOwnershipPhase::Local;
            InputOwnershipEffects::one(InputOwnershipEffect::OwnershipChanged {
                generation,
                state: InputOwnershipState::Local,
            })
        } else {
            self.phase = InputOwnershipPhase::Releasing(releasing);
            InputOwnershipEffects::empty()
        }
    }

    fn forward_input(
        &mut self,
        mut session: ActiveSession,
        sequence: InputSequence,
        kind: InputKind,
    ) -> InputOwnershipEffects {
        if let Some(previous) = session.last_input_sequence {
            if sequence == previous {
                return InputOwnershipEffects::empty();
            }
            if previous.get() == u64::MAX {
                return self.start_release(
                    session,
                    true,
                    false,
                    Some(InputOwnershipFatalReason::InputSequenceExhausted),
                );
            }
            if sequence < previous {
                return InputOwnershipEffects::empty();
            }
        }
        session.last_input_sequence = Some(sequence);
        self.phase = InputOwnershipPhase::Remote(session);
        InputOwnershipEffects::one(InputOwnershipEffect::ForwardInput {
            generation: session.generation,
            sequence,
            kind,
        })
    }

    fn start_release(
        &mut self,
        session: ActiveSession,
        reset_required: bool,
        reset_send_settled: bool,
        fatal: Option<InputOwnershipFatalReason>,
    ) -> InputOwnershipEffects {
        self.phase = InputOwnershipPhase::Releasing(ReleasingSession {
            session,
            reset_required,
            reset_send_settled: !reset_required || reset_send_settled,
            driver_released: false,
        });
        let release = InputOwnershipEffect::ReleaseDriver {
            generation: session.generation,
            driver_id: session.driver_id,
        };
        let changed = InputOwnershipEffect::OwnershipChanged {
            generation: session.generation,
            state: InputOwnershipState::Releasing,
        };
        let fatal_effect = fatal.map(|reason| InputOwnershipEffect::Fatal {
            generation: Some(session.generation),
            reason,
        });

        match (reset_required, fatal_effect) {
            (false, None) => InputOwnershipEffects::two(release, changed),
            (false, Some(fatal)) => InputOwnershipEffects::three(release, changed, fatal),
            (true, None) => InputOwnershipEffects::three(
                InputOwnershipEffect::SendRemoteReset {
                    generation: session.generation,
                    reset_id: session.reset_id,
                },
                release,
                changed,
            ),
            (true, Some(fatal)) => InputOwnershipEffects::four(
                InputOwnershipEffect::SendRemoteReset {
                    generation: session.generation,
                    reset_id: session.reset_id,
                },
                release,
                changed,
                fatal,
            ),
        }
    }

    fn reserve_session_ids(&mut self) -> Option<(DriverOperationId, RemoteResetId)> {
        let driver_raw = self.next_action_id;
        if driver_raw == 0 {
            return None;
        }
        let Some(reset_raw) = driver_raw.checked_add(1) else {
            self.next_action_id = 0;
            return None;
        };
        let driver_id = DriverOperationId(driver_raw);
        let reset_id = RemoteResetId(reset_raw);
        self.next_action_id = reset_raw.checked_add(1).unwrap_or_default();
        Some((driver_id, reset_id))
    }
}
