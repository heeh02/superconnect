use std::time::Instant;

use superconnect_core::receiver_progress::{
    ReceiverProgressConfig, ReceiverProgressEffect, ReceiverProgressEvent, ReceiverProgressPhase,
    ReceiverProgressWireV1, ScReceiverProgress, SessionGeneration, SourceFrameId,
    RECEIVER_PROGRESS_WIRE_STAGE_COUNT_V1,
};
use superconnect_core::wire::VideoFrameMeta;

const TRACKED_FRAMES: usize = 64;
const WIRE_INTERVAL_US: u64 = 100_000;

pub(super) fn observed_us(epoch: &Instant) -> u64 {
    u64::try_from(epoch.elapsed().as_micros()).unwrap_or(u64::MAX)
}

pub(super) struct ReceiverProgress {
    generation: SessionGeneration,
    decoder_generation: u64,
    reducer: ScReceiverProgress,
    last_wire_us: u64,
    last_wire_counts: [u64; RECEIVER_PROGRESS_WIRE_STAGE_COUNT_V1],
    last_wire_ids: [u32; RECEIVER_PROGRESS_WIRE_STAGE_COUNT_V1],
    last_wire_awaiting: bool,
}

impl ReceiverProgress {
    pub(super) fn new(generation: u64, started_at_us: u64) -> Result<Self, String> {
        if generation == 0 || generation > 9_007_199_254_740_991 {
            return Err("receiver generation cannot be represented in progress records".into());
        }
        let session_generation = SessionGeneration::new(generation);
        let config = ReceiverProgressConfig::new(TRACKED_FRAMES)
            .map_err(|error| format!("invalid receiver progress bounds: {error:?}"))?;
        let reducer = ScReceiverProgress::new(config, session_generation, started_at_us.max(1))
            .map_err(|error| format!("invalid receiver progress clock: {error:?}"))?;
        Ok(Self {
            generation: session_generation,
            decoder_generation: generation,
            reducer,
            last_wire_us: started_at_us,
            last_wire_counts: [0; RECEIVER_PROGRESS_WIRE_STAGE_COUNT_V1],
            last_wire_ids: [0; RECEIVER_PROGRESS_WIRE_STAGE_COUNT_V1],
            last_wire_awaiting: true,
        })
    }

    pub(super) fn decoder_generation(&self) -> u64 {
        self.decoder_generation
    }

    pub(super) fn receiver_complete(&mut self, meta: VideoFrameMeta, observed_at_us: u64) {
        self.reducer.apply(ReceiverProgressEvent::ReceiverComplete {
            generation: self.generation,
            source_frame_id: SourceFrameId::new(u64::from(meta.source_frame_id)),
            observed_at_us: observed_at_us.max(1),
            anchor: meta.is_keyframe,
        });
    }

    pub(super) fn decoder_submit(&mut self, frame_id: u32, observed_at_us: u64) {
        self.reducer.apply(ReceiverProgressEvent::DecoderSubmit {
            generation: self.generation,
            source_frame_id: SourceFrameId::new(u64::from(frame_id)),
            observed_at_us: observed_at_us.max(1),
        });
    }

    pub(super) fn decoder_output(&mut self, frame_id: u32, observed_at_us: u64) {
        self.reducer.apply(ReceiverProgressEvent::DecoderOutput {
            generation: self.generation,
            source_frame_id: SourceFrameId::new(u64::from(frame_id)),
            observed_at_us: observed_at_us.max(1),
        });
    }

    pub(super) fn discard_decoded(&mut self, frame_id: u32, observed_at_us: u64) {
        self.reducer.discard_decoded(
            self.generation,
            SourceFrameId::new(u64::from(frame_id)),
            observed_at_us.max(1),
        );
    }

    /// Called only after the UI's native paint call succeeds. XPutImage has no scan-out callback.
    pub(super) fn render_ack(&mut self, frame_id: u32, observed_at_us: u64) -> bool {
        let observed_at_us = observed_at_us.max(1);
        let source_frame_id = SourceFrameId::new(u64::from(frame_id));
        let effect = self.reducer.apply(ReceiverProgressEvent::RenderCalled {
            generation: self.generation,
            source_frame_id,
            observed_at_us,
        });
        if !matches!(effect, ReceiverProgressEffect::StageRecorded { .. }) {
            return false;
        }
        self.reducer.apply(ReceiverProgressEvent::ObservationEnded {
            generation: self.generation,
            source_frame_id,
            observed_at_us,
        });
        true
    }

    pub(super) fn start_recovery(&mut self, observed_at_us: u64) {
        if self.awaiting_keyframe() {
            return;
        }
        self.reducer.apply(ReceiverProgressEvent::RecoveryStarted {
            generation: self.generation,
            observed_at_us: observed_at_us.max(1),
        });
    }

    pub(super) fn awaiting_keyframe(&self) -> bool {
        self.reducer.snapshot(1).phase != ReceiverProgressPhase::Active
    }

    pub(super) fn wire_if_due(&mut self, observed_at_us: u64) -> Option<ReceiverProgressWireV1> {
        let observed_at_us = observed_at_us.max(1);
        if observed_at_us.saturating_sub(self.last_wire_us) < WIRE_INTERVAL_US {
            return None;
        }
        let snapshot = self.reducer.snapshot(observed_at_us);
        let mut counts = [0; RECEIVER_PROGRESS_WIRE_STAGE_COUNT_V1];
        let mut ids = [0; RECEIVER_PROGRESS_WIRE_STAGE_COUNT_V1];
        for index in 0..RECEIVER_PROGRESS_WIRE_STAGE_COUNT_V1 {
            counts[index] = snapshot.stage_counts[index];
            ids[index] = u32::try_from(snapshot.latest_source_frame_ids[index].get()).ok()?;
        }
        let awaiting = snapshot.phase != ReceiverProgressPhase::Active;
        let changed = counts != self.last_wire_counts
            || ids != self.last_wire_ids
            || awaiting != self.last_wire_awaiting;
        if !changed {
            return None;
        }
        let session_generation = u32::try_from(self.generation.get()).ok()?;
        self.last_wire_us = observed_at_us;
        self.last_wire_counts = counts;
        self.last_wire_ids = ids;
        self.last_wire_awaiting = awaiting;
        Some(ReceiverProgressWireV1 {
            session_generation,
            decoder_generation: self.decoder_generation,
            stage_counts: counts,
            latest_source_frame_ids: ids,
            awaiting_keyframe: awaiting,
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn discarded_stale_and_duplicate_acks_do_not_increment_render_counts() {
        let mut progress = ReceiverProgress::new(7, 1).unwrap();
        for frame_id in 1..=2 {
            let meta = VideoFrameMeta {
                is_synthetic: false,
                is_keyframe: frame_id == 1,
                source_frame_id: frame_id,
                capture_time_ms: 1,
                access_unit_seq: frame_id,
                stream_epoch: 1,
            };
            let at = 10 * u64::from(frame_id);
            progress.receiver_complete(meta, at);
            progress.decoder_submit(frame_id, at + 1);
            progress.decoder_output(frame_id, at + 2);
        }
        progress.discard_decoded(1, 23);
        assert!(!progress.render_ack(1, 24));
        assert!(!progress.render_ack(2, 21));
        assert!(progress.render_ack(2, 25));
        assert!(!progress.render_ack(2, 26));
        let wire = progress.wire_if_due(WIRE_INTERVAL_US + 1).unwrap();
        assert_eq!(wire.stage_counts, [2, 2, 2, 1]);
        assert_eq!(wire.latest_source_frame_ids, [2, 2, 2, 2]);
    }
}
