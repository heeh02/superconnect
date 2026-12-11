//! Bounded, platform-neutral access-unit terminal accounting.

mod types;

use types::DROP_REASON_COUNT;

pub use types::{
    AuTerminal, AuToken, DropReason, EncodedAuFact, GenerationChange, MediaLedgerConfig,
    MediaLedgerConfigError, MediaLedgerError, MediaLedgerEvent, MediaLedgerOutcome,
    MediaLedgerSnapshot, SourceFrameId, StreamGeneration, MAX_PENDING_AUS,
};

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
struct PendingAu {
    token: AuToken,
    fact: EncodedAuFact,
}

/// One ledger tracks one producer/session lineage across stream generations.
#[derive(Debug, PartialEq, Eq)]
pub struct ScMediaLedger {
    config: MediaLedgerConfig,
    stream_generation: StreamGeneration,
    active: bool,
    first_token: AuToken,
    next_token: u64,
    last_allocated_token: Option<AuToken>,
    pending: [Option<PendingAu>; MAX_PENDING_AUS],
    pending_count: usize,
    encoded: u64,
    reliable_submitted: u64,
    auxiliary_submitted: u64,
    dropped: u64,
    dropped_by_reason: [u64; DROP_REASON_COUNT],
    faulted: bool,
}

impl ScMediaLedger {
    pub fn new(
        config: MediaLedgerConfig,
        stream_generation: StreamGeneration,
    ) -> Result<Self, MediaLedgerConfigError> {
        Self::with_token_seed(config, stream_generation, 1)
    }

    pub fn with_token_seed(
        config: MediaLedgerConfig,
        stream_generation: StreamGeneration,
        first_token: u64,
    ) -> Result<Self, MediaLedgerConfigError> {
        if stream_generation == StreamGeneration::INVALID {
            return Err(MediaLedgerConfigError::InvalidStreamGeneration);
        }
        if first_token == 0 {
            return Err(MediaLedgerConfigError::InvalidTokenSeed);
        }
        Ok(Self {
            config,
            stream_generation,
            active: true,
            first_token: AuToken::new(first_token),
            next_token: first_token,
            last_allocated_token: None,
            pending: [None; MAX_PENDING_AUS],
            pending_count: 0,
            encoded: 0,
            reliable_submitted: 0,
            auxiliary_submitted: 0,
            dropped: 0,
            dropped_by_reason: [0; DROP_REASON_COUNT],
            faulted: false,
        })
    }

    pub fn apply(
        &mut self,
        event: MediaLedgerEvent,
    ) -> Result<MediaLedgerOutcome, MediaLedgerError> {
        if self.faulted {
            return Err(MediaLedgerError::LedgerFaulted);
        }
        let result = match event {
            MediaLedgerEvent::Encoded(fact) => self.record_encoded(fact),
            MediaLedgerEvent::Terminal {
                generation,
                token,
                terminal,
            } => self.record_terminal(generation, token, terminal),
            MediaLedgerEvent::GenerationChanged { generation, cause } => {
                self.change_generation(generation, cause)
            }
        };
        debug_assert!(self.invariants_hold());
        result
    }

    pub fn snapshot(&self) -> MediaLedgerSnapshot {
        MediaLedgerSnapshot {
            stream_generation: self.stream_generation,
            active: self.active,
            encoded: self.encoded,
            reliable_submitted: self.reliable_submitted,
            auxiliary_submitted: self.auxiliary_submitted,
            dropped: self.dropped,
            pending: self.pending_count as u64,
            oldest_pending_encoded_at: self
                .pending
                .iter()
                .flatten()
                .map(|pending| pending.fact.encoded_at)
                .min(),
            faulted: self.faulted,
        }
    }

    pub fn pending_fact(&self, token: AuToken) -> Option<EncodedAuFact> {
        self.pending
            .iter()
            .flatten()
            .find(|pending| pending.token == token)
            .map(|pending| pending.fact)
    }

    pub fn dropped_for(&self, reason: DropReason) -> u64 {
        self.dropped_by_reason[reason.index()]
    }

    fn record_encoded(
        &mut self,
        fact: EncodedAuFact,
    ) -> Result<MediaLedgerOutcome, MediaLedgerError> {
        self.require_generation(fact.stream_generation)?;
        if !self.active {
            return Err(MediaLedgerError::InactiveGeneration {
                generation: self.stream_generation,
            });
        }

        if self.next_token == 0 {
            return self.record_anonymous_drop(DropReason::IdentifierExhausted);
        }
        if self.pending_count >= self.config.max_pending() {
            return self.record_capacity_drop();
        }
        let Some(slot) = self.pending.iter().position(Option::is_none) else {
            self.faulted = true;
            return Err(MediaLedgerError::InternalCapacityInvariant);
        };
        if self.encoded == u64::MAX {
            self.faulted = true;
            return Err(MediaLedgerError::CounterExhausted);
        }
        let Some(token) = self.allocate_token() else {
            return self.record_anonymous_drop(DropReason::IdentifierExhausted);
        };

        self.encoded += 1;
        self.pending[slot] = Some(PendingAu { token, fact });
        self.pending_count += 1;
        Ok(MediaLedgerOutcome::EncodedPending { token })
    }

    fn record_capacity_drop(&mut self) -> Result<MediaLedgerOutcome, MediaLedgerError> {
        let reason = DropReason::LedgerCapacity;
        if !self.can_add_encoded_drop(reason, 1) {
            self.faulted = true;
            return Err(MediaLedgerError::CounterExhausted);
        }
        let Some(token) = self.allocate_token() else {
            return self.record_anonymous_drop(DropReason::IdentifierExhausted);
        };
        self.increment_encoded_drop(reason, 1);
        Ok(MediaLedgerOutcome::EncodedDropped {
            token: Some(token),
            reason,
        })
    }

    fn record_anonymous_drop(
        &mut self,
        reason: DropReason,
    ) -> Result<MediaLedgerOutcome, MediaLedgerError> {
        if !self.can_add_encoded_drop(reason, 1) {
            self.faulted = true;
            return Err(MediaLedgerError::CounterExhausted);
        }
        self.increment_encoded_drop(reason, 1);
        Ok(MediaLedgerOutcome::EncodedDropped {
            token: None,
            reason,
        })
    }

    fn record_terminal(
        &mut self,
        generation: StreamGeneration,
        token: AuToken,
        terminal: AuTerminal,
    ) -> Result<MediaLedgerOutcome, MediaLedgerError> {
        self.require_generation(generation)?;
        if !self.active {
            return Err(MediaLedgerError::InactiveGeneration {
                generation: self.stream_generation,
            });
        }
        let Some(slot) = self
            .pending
            .iter()
            .position(|pending| pending.is_some_and(|pending| pending.token == token))
        else {
            return if self.was_allocated(token) {
                Err(MediaLedgerError::DuplicateTerminal { token })
            } else {
                Err(MediaLedgerError::UnknownToken { token })
            };
        };

        if !self.can_increment_terminal(terminal) {
            self.faulted = true;
            return Err(MediaLedgerError::CounterExhausted);
        }
        self.increment_terminal(terminal);
        self.pending[slot] = None;
        self.pending_count -= 1;
        Ok(MediaLedgerOutcome::TerminalRecorded { token, terminal })
    }

    fn change_generation(
        &mut self,
        generation: StreamGeneration,
        cause: GenerationChange,
    ) -> Result<MediaLedgerOutcome, MediaLedgerError> {
        if generation == StreamGeneration::INVALID || generation <= self.stream_generation {
            return Err(MediaLedgerError::StaleGeneration {
                expected: self.stream_generation,
                received: generation,
            });
        }
        let reason = cause.drop_reason();
        let dropped_pending = self.pending_count as u64;
        if !self.can_add_drop(reason, dropped_pending) {
            self.faulted = true;
            return Err(MediaLedgerError::CounterExhausted);
        }

        let previous = self.stream_generation;
        self.increment_drop(reason, dropped_pending);
        self.pending = [None; MAX_PENDING_AUS];
        self.pending_count = 0;
        self.stream_generation = generation;
        self.active = cause.leaves_active();
        Ok(MediaLedgerOutcome::GenerationAdvanced {
            previous,
            current: generation,
            dropped_pending,
            reason,
        })
    }

    fn require_generation(&self, generation: StreamGeneration) -> Result<(), MediaLedgerError> {
        if generation != self.stream_generation {
            return Err(MediaLedgerError::StaleGeneration {
                expected: self.stream_generation,
                received: generation,
            });
        }
        Ok(())
    }

    fn allocate_token(&mut self) -> Option<AuToken> {
        if self.next_token == 0 {
            return None;
        }
        let token = AuToken::new(self.next_token);
        self.next_token = self.next_token.checked_add(1).unwrap_or(0);
        self.last_allocated_token = Some(token);
        Some(token)
    }

    fn was_allocated(&self, token: AuToken) -> bool {
        token != AuToken::INVALID
            && token >= self.first_token
            && self.last_allocated_token.is_some_and(|last| token <= last)
    }

    fn can_add_encoded_drop(&self, reason: DropReason, amount: u64) -> bool {
        self.encoded.checked_add(amount).is_some() && self.can_add_drop(reason, amount)
    }

    fn can_add_drop(&self, reason: DropReason, amount: u64) -> bool {
        self.dropped.checked_add(amount).is_some()
            && self.dropped_by_reason[reason.index()]
                .checked_add(amount)
                .is_some()
    }

    fn increment_encoded_drop(&mut self, reason: DropReason, amount: u64) {
        self.encoded += amount;
        self.increment_drop(reason, amount);
    }

    fn increment_drop(&mut self, reason: DropReason, amount: u64) {
        self.dropped += amount;
        self.dropped_by_reason[reason.index()] += amount;
    }

    fn can_increment_terminal(&self, terminal: AuTerminal) -> bool {
        match terminal {
            AuTerminal::ReliableSubmitted => self.reliable_submitted < u64::MAX,
            AuTerminal::AuxiliarySubmitted => self.auxiliary_submitted < u64::MAX,
            AuTerminal::Dropped(reason) => self.can_add_drop(reason, 1),
        }
    }

    fn increment_terminal(&mut self, terminal: AuTerminal) {
        match terminal {
            AuTerminal::ReliableSubmitted => self.reliable_submitted += 1,
            AuTerminal::AuxiliarySubmitted => self.auxiliary_submitted += 1,
            AuTerminal::Dropped(reason) => self.increment_drop(reason, 1),
        }
    }

    fn invariants_hold(&self) -> bool {
        let snapshot = self.snapshot();
        let reason_total: u128 = self
            .dropped_by_reason
            .iter()
            .map(|count| u128::from(*count))
            .sum();
        snapshot.is_conserved()
            && snapshot.pending == self.pending.iter().flatten().count() as u64
            && self.pending_count <= self.config.max_pending()
            && self.config.max_pending() <= MAX_PENDING_AUS
            && reason_total == u128::from(self.dropped)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn exhausted_counter_fails_closed_without_breaking_conservation() {
        let config = MediaLedgerConfig::new(1).unwrap();
        let mut ledger = ScMediaLedger::new(config, StreamGeneration::new(1)).unwrap();
        ledger.encoded = u64::MAX;
        ledger.dropped = u64::MAX;
        ledger.dropped_by_reason[DropReason::Policy.index()] = u64::MAX;

        assert_eq!(
            ledger.apply(MediaLedgerEvent::Encoded(EncodedAuFact {
                stream_generation: StreamGeneration::new(1),
                source_frame_id: SourceFrameId::new(1),
                encoded_bytes: 1,
                encoded_at: 1,
            })),
            Err(MediaLedgerError::CounterExhausted)
        );
        assert!(ledger.snapshot().faulted);
        assert!(ledger.snapshot().is_conserved());
        assert_eq!(
            ledger.apply(MediaLedgerEvent::GenerationChanged {
                generation: StreamGeneration::new(2),
                cause: GenerationChange::SessionReset,
            }),
            Err(MediaLedgerError::LedgerFaulted)
        );
    }
}
