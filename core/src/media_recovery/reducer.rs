use super::{
    AnchorBarrier, MediaRecoveryConfig, MediaRecoveryConfigError, MediaRecoveryEffect,
    MediaRecoveryEffects, MediaRecoveryEvent, MediaRecoveryFallbackReason, MediaRecoverySnapshot,
    MediaRecoveryState, RecoveryId, RecoveryPhase, RecoveryTimerId, RecoveryTransaction,
    SourceFrameId, StreamGeneration,
};

/// Single-owner reliable-anchor recovery reducer.
///
/// It intentionally implements neither `Clone` nor `Copy`, preventing one
/// transaction from forking and resuming the auxiliary route more than once.
#[derive(Debug, PartialEq, Eq)]
pub struct ScMediaRecovery {
    config: MediaRecoveryConfig,
    generation: StreamGeneration,
    phase: RecoveryPhase,
    next_recovery_id: u64,
    next_timer_id: u64,
}

impl ScMediaRecovery {
    pub const fn new(
        config: MediaRecoveryConfig,
        generation: StreamGeneration,
    ) -> Result<Self, MediaRecoveryConfigError> {
        if generation.get() == StreamGeneration::INVALID.get() {
            return Err(MediaRecoveryConfigError::InvalidStreamGeneration);
        }
        Ok(Self {
            config,
            generation,
            phase: RecoveryPhase::Active,
            next_recovery_id: config.first_recovery_id,
            next_timer_id: config.first_timer_id,
        })
    }

    pub fn apply(&mut self, event: MediaRecoveryEvent) -> MediaRecoveryEffects {
        if let MediaRecoveryEvent::StreamGenerationChanged { generation } = event {
            return self.change_generation(generation);
        }
        if event.generation() != self.generation {
            return MediaRecoveryEffects::empty();
        }

        match event {
            MediaRecoveryEvent::LossDetected { .. } => self.loss_detected(),
            MediaRecoveryEvent::AnchorPrepared {
                recovery_id,
                source_frame_id,
                ..
            } => self.anchor_prepared(recovery_id, source_frame_id),
            MediaRecoveryEvent::LocalSubmitted {
                recovery_id,
                source_frame_id,
                ..
            } => self.local_submitted(recovery_id, source_frame_id),
            MediaRecoveryEvent::ReceiverAccepted {
                recovery_id,
                source_frame_id,
                ..
            } => self.receiver_accepted(recovery_id, source_frame_id),
            MediaRecoveryEvent::ReceiverOutput {
                recovery_id,
                source_frame_id,
                ..
            } => self.receiver_output(recovery_id, source_frame_id),
            MediaRecoveryEvent::Timeout {
                recovery_id,
                timer_id,
                ..
            } => self.timeout(recovery_id, timer_id),
            MediaRecoveryEvent::RouteUnavailable { .. } => self.route_unavailable(),
            MediaRecoveryEvent::StreamGenerationChanged { .. } => MediaRecoveryEffects::empty(),
        }
    }

    pub const fn snapshot(&self) -> MediaRecoverySnapshot {
        let transaction = self.phase.transaction();
        MediaRecoverySnapshot {
            state: match self.phase {
                RecoveryPhase::Active => MediaRecoveryState::Active,
                RecoveryPhase::AnchorRequested(_) => MediaRecoveryState::AnchorRequested,
                RecoveryPhase::AwaitingLocalSubmission(_) => {
                    MediaRecoveryState::AwaitingLocalSubmission
                }
                RecoveryPhase::AwaitingReceiverAcceptance(_) => {
                    MediaRecoveryState::AwaitingReceiverAcceptance
                }
                RecoveryPhase::AwaitingAnchorOutput(_) => MediaRecoveryState::AwaitingAnchorOutput,
                RecoveryPhase::FallbackReliable => MediaRecoveryState::FallbackReliable,
            },
            generation: self.generation,
            recovery_id: match transaction {
                Some(value) => Some(value.recovery_id),
                None => None,
            },
            source_frame_id: match transaction {
                Some(value) => value.source_frame_id,
                None => None,
            },
            timer_id: match transaction {
                Some(value) => Some(value.timer_id),
                None => None,
            },
            attempt: match transaction {
                Some(value) => Some(value.attempt),
                None => None,
            },
            auxiliary_active: matches!(self.phase, RecoveryPhase::Active),
        }
    }

    pub fn invariants_hold(&self) -> bool {
        match self.phase {
            RecoveryPhase::Active | RecoveryPhase::FallbackReliable => true,
            RecoveryPhase::AnchorRequested(transaction) => {
                self.transaction_invariants(transaction) && transaction.source_frame_id.is_none()
            }
            RecoveryPhase::AwaitingLocalSubmission(transaction)
            | RecoveryPhase::AwaitingReceiverAcceptance(transaction)
            | RecoveryPhase::AwaitingAnchorOutput(transaction) => {
                self.transaction_invariants(transaction) && transaction.source_frame_id.is_some()
            }
        }
    }

    fn transaction_invariants(&self, transaction: RecoveryTransaction) -> bool {
        transaction.generation == self.generation
            && transaction.attempt > 0
            && transaction.attempt <= self.config.max_attempts
            && match (
                transaction.source_frame_id,
                transaction.highest_source_frame_id,
            ) {
                (Some(current), Some(highest)) => {
                    current != SourceFrameId::INVALID && current == highest
                }
                (None, _) => true,
                (Some(_), None) => false,
            }
    }

    fn loss_detected(&mut self) -> MediaRecoveryEffects {
        if !matches!(self.phase, RecoveryPhase::Active) {
            return MediaRecoveryEffects::empty();
        }
        let Some(recovery_id) = self.allocate_recovery_id() else {
            self.phase = RecoveryPhase::FallbackReliable;
            return MediaRecoveryEffects::one(MediaRecoveryEffect::FallbackReliable {
                generation: self.generation,
                recovery_id: None,
                reason: MediaRecoveryFallbackReason::IdentifierExhausted,
            });
        };
        let Some(timer_id) = self.allocate_timer_id() else {
            self.phase = RecoveryPhase::FallbackReliable;
            return MediaRecoveryEffects::one(MediaRecoveryEffect::FallbackReliable {
                generation: self.generation,
                recovery_id: Some(recovery_id),
                reason: MediaRecoveryFallbackReason::IdentifierExhausted,
            });
        };
        let transaction = RecoveryTransaction {
            generation: self.generation,
            recovery_id,
            attempt: 1,
            timer_id,
            source_frame_id: None,
            highest_source_frame_id: None,
        };
        self.phase = RecoveryPhase::AnchorRequested(transaction);
        MediaRecoveryEffects::three(
            MediaRecoveryEffect::PauseAuxiliary {
                generation: self.generation,
                recovery_id,
            },
            MediaRecoveryEffect::RequestReliableAnchor {
                generation: self.generation,
                recovery_id,
                attempt: 1,
            },
            MediaRecoveryEffect::ArmTimeout {
                generation: self.generation,
                recovery_id,
                timer_id,
                attempt: 1,
            },
        )
    }

    fn anchor_prepared(
        &mut self,
        recovery_id: RecoveryId,
        source_frame_id: SourceFrameId,
    ) -> MediaRecoveryEffects {
        if source_frame_id == SourceFrameId::INVALID {
            return MediaRecoveryEffects::empty();
        }
        let RecoveryPhase::AnchorRequested(mut transaction) = self.phase else {
            return MediaRecoveryEffects::empty();
        };
        if transaction.recovery_id != recovery_id {
            return MediaRecoveryEffects::empty();
        }
        if let Some(previous) = transaction.highest_source_frame_id {
            if source_frame_id <= previous {
                return MediaRecoveryEffects::empty();
            }
        }
        transaction.source_frame_id = Some(source_frame_id);
        transaction.highest_source_frame_id = Some(source_frame_id);
        self.phase = RecoveryPhase::AwaitingLocalSubmission(transaction);
        MediaRecoveryEffects::one(MediaRecoveryEffect::SubmitReliableAnchor {
            generation: self.generation,
            recovery_id,
            source_frame_id,
        })
    }

    fn local_submitted(
        &mut self,
        recovery_id: RecoveryId,
        source_frame_id: SourceFrameId,
    ) -> MediaRecoveryEffects {
        let RecoveryPhase::AwaitingLocalSubmission(transaction) = self.phase else {
            return MediaRecoveryEffects::empty();
        };
        if !Self::matches_anchor(transaction, recovery_id, source_frame_id) {
            return MediaRecoveryEffects::empty();
        }
        self.phase = RecoveryPhase::AwaitingReceiverAcceptance(transaction);
        MediaRecoveryEffects::empty()
    }

    fn receiver_accepted(
        &mut self,
        recovery_id: RecoveryId,
        source_frame_id: SourceFrameId,
    ) -> MediaRecoveryEffects {
        match self.phase {
            RecoveryPhase::AwaitingLocalSubmission(transaction)
            | RecoveryPhase::AwaitingReceiverAcceptance(transaction)
                if Self::matches_anchor(transaction, recovery_id, source_frame_id) =>
            {
                match self.config.barrier() {
                    AnchorBarrier::ReceiverAcceptance => self.recovered(transaction),
                    AnchorBarrier::ReceiverOutput => {
                        self.phase = RecoveryPhase::AwaitingAnchorOutput(transaction);
                        MediaRecoveryEffects::empty()
                    }
                }
            }
            RecoveryPhase::AwaitingAnchorOutput(transaction)
                if Self::matches_anchor(transaction, recovery_id, source_frame_id) =>
            {
                MediaRecoveryEffects::empty()
            }
            _ => MediaRecoveryEffects::empty(),
        }
    }

    fn receiver_output(
        &mut self,
        recovery_id: RecoveryId,
        source_frame_id: SourceFrameId,
    ) -> MediaRecoveryEffects {
        let transaction = match self.phase {
            RecoveryPhase::AwaitingLocalSubmission(transaction)
            | RecoveryPhase::AwaitingReceiverAcceptance(transaction)
            | RecoveryPhase::AwaitingAnchorOutput(transaction) => transaction,
            _ => return MediaRecoveryEffects::empty(),
        };
        if !Self::matches_anchor(transaction, recovery_id, source_frame_id) {
            return MediaRecoveryEffects::empty();
        }
        self.recovered(transaction)
    }

    fn timeout(
        &mut self,
        recovery_id: RecoveryId,
        timer_id: RecoveryTimerId,
    ) -> MediaRecoveryEffects {
        let Some(mut transaction) = self.phase.transaction() else {
            return MediaRecoveryEffects::empty();
        };
        if transaction.recovery_id != recovery_id || transaction.timer_id != timer_id {
            return MediaRecoveryEffects::empty();
        }
        if transaction.attempt >= self.config.max_attempts {
            self.phase = RecoveryPhase::FallbackReliable;
            return MediaRecoveryEffects::one(MediaRecoveryEffect::FallbackReliable {
                generation: self.generation,
                recovery_id: Some(recovery_id),
                reason: MediaRecoveryFallbackReason::AttemptsExhausted,
            });
        }
        let Some(next_timer_id) = self.allocate_timer_id() else {
            self.phase = RecoveryPhase::FallbackReliable;
            return MediaRecoveryEffects::one(MediaRecoveryEffect::FallbackReliable {
                generation: self.generation,
                recovery_id: Some(recovery_id),
                reason: MediaRecoveryFallbackReason::IdentifierExhausted,
            });
        };
        transaction.attempt += 1;
        transaction.timer_id = next_timer_id;
        transaction.source_frame_id = None;
        self.phase = RecoveryPhase::AnchorRequested(transaction);
        MediaRecoveryEffects::two(
            MediaRecoveryEffect::RequestReliableAnchor {
                generation: self.generation,
                recovery_id,
                attempt: transaction.attempt,
            },
            MediaRecoveryEffect::ArmTimeout {
                generation: self.generation,
                recovery_id,
                timer_id: next_timer_id,
                attempt: transaction.attempt,
            },
        )
    }

    fn route_unavailable(&mut self) -> MediaRecoveryEffects {
        if matches!(self.phase, RecoveryPhase::FallbackReliable) {
            return MediaRecoveryEffects::empty();
        }
        let transaction = self.phase.transaction();
        self.phase = RecoveryPhase::FallbackReliable;
        match transaction {
            Some(value) => MediaRecoveryEffects::two(
                MediaRecoveryEffect::CancelTimeout {
                    generation: self.generation,
                    recovery_id: value.recovery_id,
                    timer_id: value.timer_id,
                },
                MediaRecoveryEffect::FallbackReliable {
                    generation: self.generation,
                    recovery_id: Some(value.recovery_id),
                    reason: MediaRecoveryFallbackReason::RouteUnavailable,
                },
            ),
            None => MediaRecoveryEffects::one(MediaRecoveryEffect::FallbackReliable {
                generation: self.generation,
                recovery_id: None,
                reason: MediaRecoveryFallbackReason::RouteUnavailable,
            }),
        }
    }

    fn change_generation(&mut self, generation: StreamGeneration) -> MediaRecoveryEffects {
        if generation <= self.generation {
            return MediaRecoveryEffects::empty();
        }
        let transaction = self.phase.transaction();
        let old_generation = self.generation;
        self.generation = generation;
        self.phase = RecoveryPhase::Active;
        match transaction {
            Some(value) => MediaRecoveryEffects::one(MediaRecoveryEffect::CancelTimeout {
                generation: old_generation,
                recovery_id: value.recovery_id,
                timer_id: value.timer_id,
            }),
            None => MediaRecoveryEffects::empty(),
        }
    }

    fn recovered(&mut self, transaction: RecoveryTransaction) -> MediaRecoveryEffects {
        let Some(source_frame_id) = transaction.source_frame_id else {
            return MediaRecoveryEffects::empty();
        };
        self.phase = RecoveryPhase::Active;
        MediaRecoveryEffects::three(
            MediaRecoveryEffect::CancelTimeout {
                generation: self.generation,
                recovery_id: transaction.recovery_id,
                timer_id: transaction.timer_id,
            },
            MediaRecoveryEffect::ResumeAuxiliary {
                generation: self.generation,
                recovery_id: transaction.recovery_id,
                source_frame_id,
            },
            MediaRecoveryEffect::NotifyRecovered {
                generation: self.generation,
                recovery_id: transaction.recovery_id,
                source_frame_id,
            },
        )
    }

    const fn matches_anchor(
        transaction: RecoveryTransaction,
        recovery_id: RecoveryId,
        source_frame_id: SourceFrameId,
    ) -> bool {
        source_frame_id.get() != SourceFrameId::INVALID.get()
            && transaction.recovery_id.get() == recovery_id.get()
            && match transaction.source_frame_id {
                Some(value) => {
                    value.get() != SourceFrameId::INVALID.get()
                        && value.get() == source_frame_id.get()
                }
                None => false,
            }
    }

    fn allocate_recovery_id(&mut self) -> Option<RecoveryId> {
        let current = self.next_recovery_id;
        let id = RecoveryId::new(current)?;
        self.next_recovery_id = current.checked_add(1).unwrap_or_default();
        Some(id)
    }

    fn allocate_timer_id(&mut self) -> Option<RecoveryTimerId> {
        let current = self.next_timer_id;
        let id = RecoveryTimerId::new(current)?;
        self.next_timer_id = current.checked_add(1).unwrap_or_default();
        Some(id)
    }
}
