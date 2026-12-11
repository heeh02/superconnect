use super::{RecoveryId, RecoveryTimerId, SourceFrameId, StreamGeneration};

pub const MAX_MEDIA_RECOVERY_EFFECTS: usize = 3;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum MediaRecoveryEffect {
    PauseAuxiliary {
        generation: StreamGeneration,
        recovery_id: RecoveryId,
    },
    RequestReliableAnchor {
        generation: StreamGeneration,
        recovery_id: RecoveryId,
        attempt: u8,
    },
    SubmitReliableAnchor {
        generation: StreamGeneration,
        recovery_id: RecoveryId,
        source_frame_id: SourceFrameId,
    },
    ArmTimeout {
        generation: StreamGeneration,
        recovery_id: RecoveryId,
        timer_id: RecoveryTimerId,
        attempt: u8,
    },
    CancelTimeout {
        generation: StreamGeneration,
        recovery_id: RecoveryId,
        timer_id: RecoveryTimerId,
    },
    ResumeAuxiliary {
        generation: StreamGeneration,
        recovery_id: RecoveryId,
        source_frame_id: SourceFrameId,
    },
    FallbackReliable {
        generation: StreamGeneration,
        recovery_id: Option<RecoveryId>,
        reason: super::MediaRecoveryFallbackReason,
    },
    NotifyRecovered {
        generation: StreamGeneration,
        recovery_id: RecoveryId,
        source_frame_id: SourceFrameId,
    },
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct MediaRecoveryEffects {
    items: [Option<MediaRecoveryEffect>; MAX_MEDIA_RECOVERY_EFFECTS],
    len: u8,
}

impl MediaRecoveryEffects {
    pub const fn empty() -> Self {
        Self {
            items: [None; MAX_MEDIA_RECOVERY_EFFECTS],
            len: 0,
        }
    }

    pub(super) const fn one(first: MediaRecoveryEffect) -> Self {
        Self {
            items: [Some(first), None, None],
            len: 1,
        }
    }

    pub(super) const fn two(first: MediaRecoveryEffect, second: MediaRecoveryEffect) -> Self {
        Self {
            items: [Some(first), Some(second), None],
            len: 2,
        }
    }

    pub(super) const fn three(
        first: MediaRecoveryEffect,
        second: MediaRecoveryEffect,
        third: MediaRecoveryEffect,
    ) -> Self {
        Self {
            items: [Some(first), Some(second), Some(third)],
            len: 3,
        }
    }

    pub const fn len(&self) -> usize {
        self.len as usize
    }

    pub const fn is_empty(&self) -> bool {
        self.len == 0
    }

    pub fn iter(&self) -> impl Iterator<Item = &MediaRecoveryEffect> {
        self.items
            .iter()
            .take(self.len as usize)
            .filter_map(Option::as_ref)
    }
}
