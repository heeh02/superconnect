use super::{
    ReceiverProgressEffect, ReceiverProgressIgnoreReason, ReceiverProgressPhase, ReceiverStage,
    ScReceiverProgress, SessionGeneration, SourceFrameId, MAX_TRACKED_RECEIVER_FRAMES,
};

impl ScReceiverProgress {
    pub(super) fn validate_stage_fact(
        &mut self,
        generation: SessionGeneration,
        source_frame_id: SourceFrameId,
        observed_at_us: u64,
        stage: ReceiverStage,
    ) -> Option<ReceiverProgressEffect> {
        if generation == SessionGeneration::INVALID
            || source_frame_id == SourceFrameId::INVALID
            || observed_at_us == 0
        {
            return Some(self.ignore(
                ReceiverProgressIgnoreReason::InvalidFact,
                Some(stage),
                Some(source_frame_id),
            ));
        }
        if generation != self.generation {
            return Some(self.ignore(
                ReceiverProgressIgnoreReason::StaleGeneration,
                Some(stage),
                Some(source_frame_id),
            ));
        }
        if stage == ReceiverStage::ReceiverComplete && observed_at_us < self.phase_since_us {
            return Some(self.ignore(
                ReceiverProgressIgnoreReason::TimestampRegression,
                Some(stage),
                Some(source_frame_id),
            ));
        }
        None
    }

    pub(super) fn validate_lifecycle_fact(
        &mut self,
        generation: SessionGeneration,
        observed_at_us: u64,
    ) -> Option<ReceiverProgressEffect> {
        if generation == SessionGeneration::INVALID || observed_at_us == 0 {
            return Some(self.ignore(ReceiverProgressIgnoreReason::InvalidFact, None, None));
        }
        if generation != self.generation {
            return Some(self.ignore(ReceiverProgressIgnoreReason::StaleGeneration, None, None));
        }
        if observed_at_us < self.latest_event_at_us {
            return Some(self.ignore(
                ReceiverProgressIgnoreReason::TimestampRegression,
                None,
                None,
            ));
        }
        None
    }

    pub(super) fn record_stage_fact(
        &mut self,
        stage: ReceiverStage,
        source_frame_id: SourceFrameId,
        observed_at_us: u64,
    ) {
        let index = stage.index();
        self.stage_counts[index] = self.stage_counts[index].saturating_add(1);
        if source_frame_id > self.latest_source_frame_ids[index] {
            self.latest_source_frame_ids[index] = source_frame_id;
            self.latest_observed_at_us[index] = observed_at_us;
        }
        self.latest_event_at_us = self.latest_event_at_us.max(observed_at_us);
    }

    pub(super) fn ignore(
        &mut self,
        reason: ReceiverProgressIgnoreReason,
        stage: Option<ReceiverStage>,
        source_frame_id: Option<SourceFrameId>,
    ) -> ReceiverProgressEffect {
        // Repeating the same accepted fact is strictly idempotent, including diagnostics.
        if reason != ReceiverProgressIgnoreReason::Duplicate {
            let index = reason.index();
            self.ignored_counts[index] = self.ignored_counts[index].saturating_add(1);
        }
        ReceiverProgressEffect::Ignored {
            reason,
            stage,
            source_frame_id,
        }
    }

    pub(super) fn frame_index(&self, source_frame_id: SourceFrameId) -> Option<usize> {
        self.frames[..self.config.max_tracked_frames]
            .iter()
            .position(|candidate| {
                candidate.is_some_and(|frame| frame.source_frame_id == source_frame_id)
            })
    }

    pub(super) fn available_slot(&mut self) -> Option<usize> {
        if let Some(index) = self.frames[..self.config.max_tracked_frames]
            .iter()
            .position(Option::is_none)
        {
            return Some(index);
        }
        let oldest_presented = self.frames[..self.config.max_tracked_frames]
            .iter()
            .enumerate()
            .filter_map(|(index, candidate)| {
                candidate
                    .filter(|frame| frame.stage == ReceiverStage::Presented)
                    .map(|frame| (index, frame.source_frame_id))
            })
            .min_by_key(|(_, source_frame_id)| *source_frame_id)
            .map(|(index, _)| index)?;
        self.frames[oldest_presented] = None;
        Some(oldest_presented)
    }

    pub(super) fn clear_frames(&mut self) -> u64 {
        let count = self.frames.iter().flatten().count() as u64;
        self.frames = [None; MAX_TRACKED_RECEIVER_FRAMES];
        self.latest_observation_ended_source_frame_id = SourceFrameId::INVALID;
        count
    }

    pub fn invariants_hold(&self) -> bool {
        let active = &self.frames[..self.config.max_tracked_frames];
        let inactive = &self.frames[self.config.max_tracked_frames..];
        if inactive.iter().any(Option::is_some)
            || self.generation == SessionGeneration::INVALID
            || self.phase_since_us == 0
            || (self.phase == ReceiverProgressPhase::Fatal) != self.fatal_reason.is_some()
        {
            return false;
        }
        for (index, frame) in active.iter().flatten().enumerate() {
            if frame.source_frame_id == SourceFrameId::INVALID
                || frame.timestamps[0] == 0
                || active
                    .iter()
                    .flatten()
                    .skip(index + 1)
                    .any(|other| other.source_frame_id == frame.source_frame_id)
            {
                return false;
            }
            let reached = frame.stage.index();
            if frame.timestamps[..=reached].contains(&0)
                || frame.timestamps[reached + 1..]
                    .iter()
                    .any(|value| *value != 0)
                || frame.timestamps[..=reached]
                    .windows(2)
                    .any(|pair| pair[1] < pair[0])
            {
                return false;
            }
        }
        self.stage_counts.windows(2).all(|pair| pair[1] <= pair[0])
            && self
                .latest_source_frame_ids
                .windows(2)
                .all(|pair| pair[1] <= pair[0])
            && self
                .latest_source_frame_ids
                .iter()
                .zip(self.latest_observed_at_us)
                .all(|(source, timestamp)| (*source == SourceFrameId::INVALID) == (timestamp == 0))
    }
}
