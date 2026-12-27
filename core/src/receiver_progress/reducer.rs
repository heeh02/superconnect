use super::{
    ReceiverFatalReason, ReceiverProgressConfig, ReceiverProgressConfigError,
    ReceiverProgressEffect, ReceiverProgressEvent, ReceiverProgressIgnoreReason,
    ReceiverProgressPhase, ReceiverStage, SessionGeneration, SourceFrameId,
    MAX_TRACKED_RECEIVER_FRAMES, RECEIVER_IGNORE_REASON_COUNT, RECEIVER_STAGE_COUNT,
    RECEIVER_TRANSITION_COUNT,
};

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(super) struct FrameProgress {
    pub source_frame_id: SourceFrameId,
    pub anchor: bool,
    pub stage: ReceiverStage,
    pub timestamps: [u64; RECEIVER_STAGE_COUNT],
}

/// One serially accessed owner for one receiver session lineage.
#[derive(Debug, PartialEq, Eq)]
pub struct ScReceiverProgress {
    pub(super) config: ReceiverProgressConfig,
    pub(super) generation: SessionGeneration,
    pub(super) phase: ReceiverProgressPhase,
    pub(super) fatal_reason: Option<ReceiverFatalReason>,
    pub(super) phase_since_us: u64,
    pub(super) latest_event_at_us: u64,
    pub(super) frames: [Option<FrameProgress>; MAX_TRACKED_RECEIVER_FRAMES],
    pub(super) stage_counts: [u64; RECEIVER_STAGE_COUNT],
    pub(super) latest_source_frame_ids: [SourceFrameId; RECEIVER_STAGE_COUNT],
    pub(super) latest_observed_at_us: [u64; RECEIVER_STAGE_COUNT],
    pub(super) last_stage_latency_us: [u64; RECEIVER_TRANSITION_COUNT],
    pub(super) max_stage_latency_us: [u64; RECEIVER_TRANSITION_COUNT],
    pub(super) ignored_counts: [u64; RECEIVER_IGNORE_REASON_COUNT],
    pub(super) reset_count: u64,
    pub(super) recovery_count: u64,
    pub(super) fatal_count: u64,
    pub(super) latest_observation_ended_source_frame_id: SourceFrameId,
}

impl ScReceiverProgress {
    pub fn new(
        config: ReceiverProgressConfig,
        generation: SessionGeneration,
        started_at_us: u64,
    ) -> Result<Self, ReceiverProgressConfigError> {
        if generation == SessionGeneration::INVALID {
            return Err(ReceiverProgressConfigError::InvalidSessionGeneration);
        }
        if started_at_us == 0 {
            return Err(ReceiverProgressConfigError::InvalidTimestamp);
        }
        Ok(Self {
            config,
            generation,
            phase: ReceiverProgressPhase::AwaitingAnchor,
            fatal_reason: None,
            phase_since_us: started_at_us,
            latest_event_at_us: started_at_us,
            frames: [None; MAX_TRACKED_RECEIVER_FRAMES],
            stage_counts: [0; RECEIVER_STAGE_COUNT],
            latest_source_frame_ids: [SourceFrameId::INVALID; RECEIVER_STAGE_COUNT],
            latest_observed_at_us: [0; RECEIVER_STAGE_COUNT],
            last_stage_latency_us: [0; RECEIVER_TRANSITION_COUNT],
            max_stage_latency_us: [0; RECEIVER_TRANSITION_COUNT],
            ignored_counts: [0; RECEIVER_IGNORE_REASON_COUNT],
            reset_count: 0,
            recovery_count: 0,
            fatal_count: 0,
            latest_observation_ended_source_frame_id: SourceFrameId::INVALID,
        })
    }

    pub fn apply(&mut self, event: ReceiverProgressEvent) -> ReceiverProgressEffect {
        let effect = match event {
            ReceiverProgressEvent::ReceiverComplete {
                generation,
                source_frame_id,
                observed_at_us,
                anchor,
            } => self.record_receiver_complete(generation, source_frame_id, observed_at_us, anchor),
            ReceiverProgressEvent::DecoderSubmit {
                generation,
                source_frame_id,
                observed_at_us,
            } => self.record_next(
                generation,
                source_frame_id,
                observed_at_us,
                ReceiverStage::DecoderSubmit,
            ),
            ReceiverProgressEvent::DecoderOutput {
                generation,
                source_frame_id,
                observed_at_us,
            } => self.record_next(
                generation,
                source_frame_id,
                observed_at_us,
                ReceiverStage::DecoderOutput,
            ),
            ReceiverProgressEvent::RenderCalled {
                generation,
                source_frame_id,
                observed_at_us,
            } => self.record_next(
                generation,
                source_frame_id,
                observed_at_us,
                ReceiverStage::RenderCalled,
            ),
            ReceiverProgressEvent::Presented {
                generation,
                source_frame_id,
                observed_at_us,
            } => self.record_next(
                generation,
                source_frame_id,
                observed_at_us,
                ReceiverStage::Presented,
            ),
            ReceiverProgressEvent::ObservationEnded {
                generation,
                source_frame_id,
                observed_at_us,
            } => self.end_observation(generation, source_frame_id, observed_at_us),
            ReceiverProgressEvent::AwaitingAnchor {
                generation,
                observed_at_us,
            } => self.change_phase(
                generation,
                observed_at_us,
                ReceiverProgressPhase::AwaitingAnchor,
            ),
            ReceiverProgressEvent::RecoveryStarted {
                generation,
                observed_at_us,
            } => self.start_recovery(generation, observed_at_us),
            ReceiverProgressEvent::Fatal {
                generation,
                observed_at_us,
                reason,
            } => self.latch_fatal(generation, observed_at_us, reason),
            ReceiverProgressEvent::Reset {
                generation,
                observed_at_us,
            } => self.reset(generation, observed_at_us),
        };
        debug_assert!(self.invariants_hold());
        effect
    }

    /// Retire an owned decoded frame superseded before the UI took it. This frees
    /// tracking capacity without reporting a render call or physical presentation.
    /// A stale generation, missing frame, wrong stage or regressing timestamp is inert.
    pub fn discard_decoded(
        &mut self,
        generation: SessionGeneration,
        source_frame_id: SourceFrameId,
        observed_at_us: u64,
    ) -> bool {
        if generation != self.generation {
            return false;
        }
        let Some(index) = self.frame_index(source_frame_id) else {
            return false;
        };
        let Some(frame) = self.frames[index] else {
            return false;
        };
        if frame.stage != ReceiverStage::DecoderOutput
            || observed_at_us < frame.timestamps[ReceiverStage::DecoderOutput.index()]
        {
            return false;
        }
        self.frames[index] = None;
        self.latest_event_at_us = self.latest_event_at_us.max(observed_at_us);
        debug_assert!(self.invariants_hold());
        true
    }

    fn record_receiver_complete(
        &mut self,
        generation: SessionGeneration,
        source_frame_id: SourceFrameId,
        observed_at_us: u64,
        anchor: bool,
    ) -> ReceiverProgressEffect {
        if let Some(effect) = self.validate_stage_fact(
            generation,
            source_frame_id,
            observed_at_us,
            ReceiverStage::ReceiverComplete,
        ) {
            return effect;
        }
        if self.frame_index(source_frame_id).is_some()
            || source_frame_id == self.latest_source_frame_ids[0]
        {
            return self.ignore(
                ReceiverProgressIgnoreReason::Duplicate,
                Some(ReceiverStage::ReceiverComplete),
                Some(source_frame_id),
            );
        }
        if source_frame_id < self.latest_source_frame_ids[0] {
            return self.ignore(
                ReceiverProgressIgnoreReason::StaleFrame,
                Some(ReceiverStage::ReceiverComplete),
                Some(source_frame_id),
            );
        }

        // Native decoding is asynchronous: later AUs can arrive while the anchor is queued.
        // Keep their real stage facts without activating the stream before anchor output.
        let anchor_pending = self.frames[..self.config.max_tracked_frames]
            .iter()
            .flatten()
            .any(|frame| frame.anchor);
        let should_track = self.phase != ReceiverProgressPhase::Fatal
            && (self.phase == ReceiverProgressPhase::Active || anchor || anchor_pending);
        if should_track {
            let Some(slot) = self.available_slot() else {
                return self.ignore(
                    ReceiverProgressIgnoreReason::Capacity,
                    Some(ReceiverStage::ReceiverComplete),
                    Some(source_frame_id),
                );
            };
            let mut timestamps = [0; RECEIVER_STAGE_COUNT];
            timestamps[0] = observed_at_us;
            self.frames[slot] = Some(FrameProgress {
                source_frame_id,
                anchor,
                stage: ReceiverStage::ReceiverComplete,
                timestamps,
            });
        }
        self.record_stage_fact(
            ReceiverStage::ReceiverComplete,
            source_frame_id,
            observed_at_us,
        );
        ReceiverProgressEffect::StageRecorded {
            stage: ReceiverStage::ReceiverComplete,
            source_frame_id,
            tracked: should_track,
            anchor_activated: false,
        }
    }

    fn record_next(
        &mut self,
        generation: SessionGeneration,
        source_frame_id: SourceFrameId,
        observed_at_us: u64,
        stage: ReceiverStage,
    ) -> ReceiverProgressEffect {
        if let Some(effect) =
            self.validate_stage_fact(generation, source_frame_id, observed_at_us, stage)
        {
            return effect;
        }
        if self.phase == ReceiverProgressPhase::Fatal {
            return self.ignore(
                ReceiverProgressIgnoreReason::Fatal,
                Some(stage),
                Some(source_frame_id),
            );
        }
        let Some(index) = self.frame_index(source_frame_id) else {
            let reason = if matches!(
                self.phase,
                ReceiverProgressPhase::AwaitingAnchor | ReceiverProgressPhase::Recovering
            ) && source_frame_id <= self.latest_source_frame_ids[0]
            {
                ReceiverProgressIgnoreReason::AwaitingAnchor
            } else if source_frame_id < self.latest_source_frame_ids[0] {
                ReceiverProgressIgnoreReason::StaleFrame
            } else {
                ReceiverProgressIgnoreReason::OutOfOrder
            };
            return self.ignore(reason, Some(stage), Some(source_frame_id));
        };
        let frame = self.frames[index].expect("located frame must exist");
        if stage <= frame.stage {
            return self.ignore(
                ReceiverProgressIgnoreReason::Duplicate,
                Some(stage),
                Some(source_frame_id),
            );
        }
        if stage.index() != frame.stage.index() + 1 {
            return self.ignore(
                ReceiverProgressIgnoreReason::OutOfOrder,
                Some(stage),
                Some(source_frame_id),
            );
        }
        let previous_at_us = frame.timestamps[frame.stage.index()];
        if observed_at_us < previous_at_us {
            return self.ignore(
                ReceiverProgressIgnoreReason::TimestampRegression,
                Some(stage),
                Some(source_frame_id),
            );
        }

        let transition = stage.index() - 1;
        let latency = observed_at_us - previous_at_us;
        self.last_stage_latency_us[transition] = latency;
        self.max_stage_latency_us[transition] = self.max_stage_latency_us[transition].max(latency);
        let mut advanced = frame;
        advanced.stage = stage;
        advanced.timestamps[stage.index()] = observed_at_us;
        self.frames[index] = Some(advanced);
        self.record_stage_fact(stage, source_frame_id, observed_at_us);

        let anchor_activated = stage == ReceiverStage::DecoderOutput
            && advanced.anchor
            && matches!(
                self.phase,
                ReceiverProgressPhase::AwaitingAnchor | ReceiverProgressPhase::Recovering
            );
        if anchor_activated {
            self.phase = ReceiverProgressPhase::Active;
            self.phase_since_us = observed_at_us;
            self.fatal_reason = None;
        }
        ReceiverProgressEffect::StageRecorded {
            stage,
            source_frame_id,
            tracked: true,
            anchor_activated,
        }
    }

    fn end_observation(
        &mut self,
        generation: SessionGeneration,
        source_frame_id: SourceFrameId,
        observed_at_us: u64,
    ) -> ReceiverProgressEffect {
        if let Some(effect) = self.validate_stage_fact(
            generation,
            source_frame_id,
            observed_at_us,
            ReceiverStage::RenderCalled,
        ) {
            return effect;
        }
        if self.phase == ReceiverProgressPhase::Fatal {
            return self.ignore(
                ReceiverProgressIgnoreReason::Fatal,
                Some(ReceiverStage::RenderCalled),
                Some(source_frame_id),
            );
        }
        let Some(index) = self.frame_index(source_frame_id) else {
            let reason = if source_frame_id == self.latest_observation_ended_source_frame_id {
                ReceiverProgressIgnoreReason::Duplicate
            } else if source_frame_id < self.latest_source_frame_ids[0] {
                ReceiverProgressIgnoreReason::StaleFrame
            } else {
                ReceiverProgressIgnoreReason::OutOfOrder
            };
            return self.ignore(
                reason,
                Some(ReceiverStage::RenderCalled),
                Some(source_frame_id),
            );
        };
        let frame = self.frames[index].expect("located frame must exist");
        if frame.stage != ReceiverStage::RenderCalled {
            return self.ignore(
                ReceiverProgressIgnoreReason::OutOfOrder,
                Some(ReceiverStage::RenderCalled),
                Some(source_frame_id),
            );
        }
        if observed_at_us < frame.timestamps[ReceiverStage::RenderCalled.index()] {
            return self.ignore(
                ReceiverProgressIgnoreReason::TimestampRegression,
                Some(ReceiverStage::RenderCalled),
                Some(source_frame_id),
            );
        }
        self.frames[index] = None;
        self.latest_observation_ended_source_frame_id = source_frame_id;
        self.latest_event_at_us = self.latest_event_at_us.max(observed_at_us);
        ReceiverProgressEffect::ObservationEnded { source_frame_id }
    }
}
