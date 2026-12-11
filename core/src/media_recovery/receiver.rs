//! Receiver-only enhanced anchor correlation. No codec or ordinary-media admission policy.

use std::num::NonZeroU64;

/// Identity from an authenticated canonical marker, retained without caller buffers.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct ReceiverAnchorIdentity {
    pub stream_epoch: NonZeroU64,
    pub recovery_id: NonZeroU64,
    pub source_frame_id: NonZeroU64,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct ReceiverAnchorBinding {
    pub identity: ReceiverAnchorIdentity,
    pub decoder_generation: NonZeroU64,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum MediaReceiverEvent {
    Marker(ReceiverAnchorBinding),
    Frame {
        decoder_generation: NonZeroU64,
        stream_epoch: NonZeroU64,
        source_frame_id: NonZeroU64,
        keyframe: bool,
    },
    Accepted(ReceiverAnchorBinding),
    Output(ReceiverAnchorBinding),
    DecoderReset(NonZeroU64),
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum MediaReceiverIgnore {
    NoCorrelation,
    StaleDecoder,
    DuplicateOrOlder,
    FrameMismatch,
    OutOfOrder,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum MediaReceiverResult {
    Ignored(MediaReceiverIgnore),
    RejectedEpoch,
    Pending(ReceiverAnchorBinding),
    Armed(ReceiverAnchorBinding),
    Bound(ReceiverAnchorBinding),
    AcceptedAck(ReceiverAnchorBinding),
    OutputAck(ReceiverAnchorBinding),
    Reset,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum Stage {
    PendingEpoch,
    Armed,
    Bound,
    Accepted,
    Completed,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
struct Correlation {
    binding: ReceiverAnchorBinding,
    stage: Stage,
}

/// One handle per media binding. Dropping it is the only way to clear stream authority.
/// Decoder generations are the existing owner's strictly increasing replacement counter.
pub struct ScMediaReceiver {
    decoder_generation: NonZeroU64,
    stream_epoch: Option<NonZeroU64>,
    watermark: Option<ReceiverAnchorIdentity>,
    correlation: Option<Correlation>,
}

impl ScMediaReceiver {
    pub const fn new(decoder_generation: NonZeroU64) -> Self {
        Self {
            decoder_generation,
            stream_epoch: None,
            watermark: None,
            correlation: None,
        }
    }

    pub fn apply(&mut self, event: MediaReceiverEvent) -> MediaReceiverResult {
        match event {
            MediaReceiverEvent::Marker(binding) => self.marker(binding),
            MediaReceiverEvent::Frame {
                decoder_generation,
                stream_epoch,
                source_frame_id,
                keyframe,
            } => self.frame(decoder_generation, stream_epoch, source_frame_id, keyframe),
            MediaReceiverEvent::Accepted(binding) => self.completion(binding, false),
            MediaReceiverEvent::Output(binding) => self.completion(binding, true),
            MediaReceiverEvent::DecoderReset(generation) => {
                if generation <= self.decoder_generation {
                    return MediaReceiverResult::Ignored(MediaReceiverIgnore::StaleDecoder);
                }
                self.decoder_generation = generation;
                self.correlation = None;
                MediaReceiverResult::Reset
            }
        }
    }

    fn marker(&mut self, binding: ReceiverAnchorBinding) -> MediaReceiverResult {
        if self
            .stream_epoch
            .is_some_and(|epoch| epoch != binding.identity.stream_epoch)
        {
            return MediaReceiverResult::RejectedEpoch;
        }
        if binding.decoder_generation < self.decoder_generation {
            return MediaReceiverResult::Ignored(MediaReceiverIgnore::StaleDecoder);
        }
        // Pending markers have no authority over another epoch and cannot poison its watermark.
        let previous = self
            .watermark
            .or_else(|| self.correlation.map(|c| c.binding.identity));
        if previous.is_some_and(|old| {
            old.stream_epoch == binding.identity.stream_epoch && !newer(binding.identity, old)
        }) {
            return MediaReceiverResult::Ignored(MediaReceiverIgnore::DuplicateOrOlder);
        }
        if self.stream_epoch.is_none() {
            self.correlation = Some(Correlation {
                binding,
                stage: Stage::PendingEpoch,
            });
            return MediaReceiverResult::Pending(binding);
        }
        self.arm(binding);
        MediaReceiverResult::Armed(binding)
    }

    fn arm(&mut self, binding: ReceiverAnchorBinding) {
        self.watermark = Some(binding.identity);
        self.decoder_generation = binding.decoder_generation;
        self.correlation = Some(Correlation {
            binding,
            stage: Stage::Armed,
        });
    }

    fn frame(
        &mut self,
        decoder_generation: NonZeroU64,
        stream_epoch: NonZeroU64,
        source_frame_id: NonZeroU64,
        keyframe: bool,
    ) -> MediaReceiverResult {
        // Fence obsolete decoder work before it can establish a new binding's epoch.
        if decoder_generation != self.decoder_generation {
            return MediaReceiverResult::Ignored(MediaReceiverIgnore::StaleDecoder);
        }
        if self.stream_epoch.is_some_and(|epoch| epoch != stream_epoch) {
            return MediaReceiverResult::RejectedEpoch;
        }
        self.stream_epoch = Some(stream_epoch);
        let Some(mut correlation) = self.correlation else {
            return MediaReceiverResult::Ignored(MediaReceiverIgnore::NoCorrelation);
        };
        let promoted = correlation.stage == Stage::PendingEpoch;
        if promoted {
            if correlation.binding.identity.stream_epoch != stream_epoch {
                self.correlation = None;
                return MediaReceiverResult::RejectedEpoch;
            }
            self.arm(correlation.binding);
            correlation.stage = Stage::Armed;
        }
        if keyframe
            && correlation.binding.identity.source_frame_id == source_frame_id
            && matches!(correlation.stage, Stage::Armed | Stage::Bound)
        {
            correlation.stage = Stage::Bound;
            self.correlation = Some(correlation);
            // This may name the pending marker's replacement decoder, not the input generation.
            return MediaReceiverResult::Bound(correlation.binding);
        }
        if promoted {
            MediaReceiverResult::Armed(correlation.binding)
        } else {
            MediaReceiverResult::Ignored(MediaReceiverIgnore::FrameMismatch)
        }
    }

    fn completion(&mut self, binding: ReceiverAnchorBinding, output: bool) -> MediaReceiverResult {
        if binding.decoder_generation != self.decoder_generation {
            return MediaReceiverResult::Ignored(MediaReceiverIgnore::StaleDecoder);
        }
        let Some(mut correlation) = self.correlation else {
            return MediaReceiverResult::Ignored(MediaReceiverIgnore::NoCorrelation);
        };
        if correlation.binding != binding {
            return MediaReceiverResult::Ignored(MediaReceiverIgnore::FrameMismatch);
        }
        match (correlation.stage, output) {
            (Stage::Bound, false) => {
                correlation.stage = Stage::Accepted;
                self.correlation = Some(correlation);
                MediaReceiverResult::AcceptedAck(binding)
            }
            (Stage::Accepted, true) => {
                correlation.stage = Stage::Completed;
                self.correlation = Some(correlation);
                MediaReceiverResult::OutputAck(binding)
            }
            (Stage::Accepted | Stage::Completed, _) => {
                MediaReceiverResult::Ignored(MediaReceiverIgnore::DuplicateOrOlder)
            }
            _ => MediaReceiverResult::Ignored(MediaReceiverIgnore::OutOfOrder),
        }
    }
}

fn newer(candidate: ReceiverAnchorIdentity, previous: ReceiverAnchorIdentity) -> bool {
    candidate.recovery_id > previous.recovery_id
        || (candidate.recovery_id == previous.recovery_id
            && candidate.source_frame_id > previous.source_frame_id)
}
