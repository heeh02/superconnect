use super::{
    ReceiverFatalReason, ReceiverProgressEffect, ReceiverProgressIgnoreReason,
    ReceiverProgressPhase, ScReceiverProgress, SessionGeneration, SourceFrameId,
    RECEIVER_STAGE_COUNT, RECEIVER_TRANSITION_COUNT,
};

impl ScReceiverProgress {
    pub(super) fn start_recovery(
        &mut self,
        generation: SessionGeneration,
        observed_at_us: u64,
    ) -> ReceiverProgressEffect {
        let effect = self.change_phase(
            generation,
            observed_at_us,
            ReceiverProgressPhase::Recovering,
        );
        if matches!(effect, ReceiverProgressEffect::PhaseChanged { .. }) {
            self.recovery_count = self.recovery_count.saturating_add(1);
        }
        effect
    }

    pub(super) fn change_phase(
        &mut self,
        generation: SessionGeneration,
        observed_at_us: u64,
        current: ReceiverProgressPhase,
    ) -> ReceiverProgressEffect {
        if let Some(effect) = self.validate_lifecycle_fact(generation, observed_at_us) {
            return effect;
        }
        if self.phase == ReceiverProgressPhase::Fatal {
            return self.ignore(ReceiverProgressIgnoreReason::Fatal, None, None);
        }
        if self.phase == current {
            return self.ignore(ReceiverProgressIgnoreReason::Duplicate, None, None);
        }
        let previous = self.phase;
        let flushed_frames = self.clear_frames();
        self.phase = current;
        self.fatal_reason = None;
        self.phase_since_us = observed_at_us;
        self.latest_event_at_us = observed_at_us;
        ReceiverProgressEffect::PhaseChanged {
            previous,
            current,
            generation,
            flushed_frames,
        }
    }

    pub(super) fn latch_fatal(
        &mut self,
        generation: SessionGeneration,
        observed_at_us: u64,
        reason: ReceiverFatalReason,
    ) -> ReceiverProgressEffect {
        if let Some(effect) = self.validate_lifecycle_fact(generation, observed_at_us) {
            return effect;
        }
        if self.phase == ReceiverProgressPhase::Fatal {
            return self.ignore(ReceiverProgressIgnoreReason::Duplicate, None, None);
        }
        let previous = self.phase;
        let flushed_frames = self.clear_frames();
        self.phase = ReceiverProgressPhase::Fatal;
        self.fatal_reason = Some(reason);
        self.phase_since_us = observed_at_us;
        self.latest_event_at_us = observed_at_us;
        self.fatal_count = self.fatal_count.saturating_add(1);
        ReceiverProgressEffect::FatalLatched {
            previous,
            generation,
            reason,
            flushed_frames,
        }
    }

    pub(super) fn reset(
        &mut self,
        generation: SessionGeneration,
        observed_at_us: u64,
    ) -> ReceiverProgressEffect {
        if generation == SessionGeneration::INVALID || observed_at_us == 0 {
            return self.ignore(ReceiverProgressIgnoreReason::InvalidFact, None, None);
        }
        if generation < self.generation {
            return self.ignore(ReceiverProgressIgnoreReason::StaleGeneration, None, None);
        }
        if generation == self.generation {
            return self.ignore(ReceiverProgressIgnoreReason::Duplicate, None, None);
        }
        let previous = self.phase;
        let flushed_frames = self.clear_frames();
        self.generation = generation;
        self.phase = ReceiverProgressPhase::AwaitingAnchor;
        self.fatal_reason = None;
        self.phase_since_us = observed_at_us;
        self.latest_event_at_us = observed_at_us;
        self.latest_source_frame_ids = [SourceFrameId::INVALID; RECEIVER_STAGE_COUNT];
        self.latest_observed_at_us = [0; RECEIVER_STAGE_COUNT];
        self.last_stage_latency_us = [0; RECEIVER_TRANSITION_COUNT];
        self.max_stage_latency_us = [0; RECEIVER_TRANSITION_COUNT];
        self.reset_count = self.reset_count.saturating_add(1);
        ReceiverProgressEffect::PhaseChanged {
            previous,
            current: ReceiverProgressPhase::AwaitingAnchor,
            generation,
            flushed_frames,
        }
    }
}
