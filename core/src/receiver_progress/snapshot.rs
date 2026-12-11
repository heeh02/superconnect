use super::{
    reducer::FrameProgress, ReceiverBottleneck, ReceiverBottleneckStage, ReceiverProgressPhase,
    ReceiverProgressSnapshot, ReceiverStage, ScReceiverProgress, SourceFrameId,
};

impl ScReceiverProgress {
    pub fn snapshot(&self, observed_at_us: u64) -> ReceiverProgressSnapshot {
        let bottleneck = self.bottleneck(observed_at_us);
        ReceiverProgressSnapshot {
            phase: self.phase,
            fatal_reason: self.fatal_reason,
            session_generation: self.generation,
            phase_since_us: self.phase_since_us,
            phase_age_us: observed_at_us.saturating_sub(self.phase_since_us),
            latest_event_at_us: self.latest_event_at_us,
            tracked_frames: self.frames.iter().flatten().count(),
            in_flight_frames: self
                .frames
                .iter()
                .flatten()
                .filter(|frame| frame.stage != ReceiverStage::Presented)
                .count(),
            stage_counts: self.stage_counts,
            latest_source_frame_ids: self.latest_source_frame_ids,
            latest_observed_at_us: self.latest_observed_at_us,
            last_stage_latency_us: self.last_stage_latency_us,
            max_stage_latency_us: self.max_stage_latency_us,
            ignored_counts: self.ignored_counts,
            reset_count: self.reset_count,
            recovery_count: self.recovery_count,
            fatal_count: self.fatal_count,
            bottleneck,
        }
    }

    fn bottleneck(&self, observed_at_us: u64) -> ReceiverBottleneck {
        if self.phase == ReceiverProgressPhase::Fatal {
            return ReceiverBottleneck {
                stage: ReceiverBottleneckStage::Fatal,
                source_frame_id: None,
                since_us: self.phase_since_us,
                age_us: observed_at_us.saturating_sub(self.phase_since_us),
            };
        }

        let oldest_in_flight = self
            .frames
            .iter()
            .flatten()
            .filter(|frame| frame.stage != ReceiverStage::Presented)
            .min_by_key(|frame| frame.source_frame_id);
        if let Some(frame) = oldest_in_flight {
            return frame_bottleneck(*frame, observed_at_us);
        }

        if matches!(
            self.phase,
            ReceiverProgressPhase::AwaitingAnchor | ReceiverProgressPhase::Recovering
        ) {
            let latest = self.latest_source_frame_ids[ReceiverStage::ReceiverComplete.index()];
            return ReceiverBottleneck {
                stage: ReceiverBottleneckStage::AwaitingAnchor,
                source_frame_id: (latest != SourceFrameId::INVALID).then_some(latest),
                since_us: self.phase_since_us,
                age_us: observed_at_us.saturating_sub(self.phase_since_us),
            };
        }

        ReceiverBottleneck {
            stage: ReceiverBottleneckStage::None,
            source_frame_id: None,
            since_us: 0,
            age_us: 0,
        }
    }
}

fn frame_bottleneck(frame: FrameProgress, observed_at_us: u64) -> ReceiverBottleneck {
    let (stage, since_us) = match frame.stage {
        ReceiverStage::ReceiverComplete => (
            ReceiverBottleneckStage::DecoderSubmit,
            frame.timestamps[ReceiverStage::ReceiverComplete.index()],
        ),
        ReceiverStage::DecoderSubmit => (
            ReceiverBottleneckStage::DecoderOutput,
            frame.timestamps[ReceiverStage::DecoderSubmit.index()],
        ),
        ReceiverStage::DecoderOutput => (
            ReceiverBottleneckStage::RenderCalled,
            frame.timestamps[ReceiverStage::DecoderOutput.index()],
        ),
        ReceiverStage::RenderCalled => (
            ReceiverBottleneckStage::Presented,
            frame.timestamps[ReceiverStage::RenderCalled.index()],
        ),
        ReceiverStage::Presented => unreachable!("presented frames are not in flight"),
    };
    ReceiverBottleneck {
        stage,
        source_frame_id: Some(frame.source_frame_id),
        since_us,
        age_us: observed_at_us.saturating_sub(since_us),
    }
}
