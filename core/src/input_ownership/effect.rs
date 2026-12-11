use super::{
    DriverOperationId, InputKind, InputOwnershipFatalReason, InputOwnershipState, InputSequence,
    RemoteResetId, SessionGeneration, MAX_INPUT_OWNERSHIP_EFFECTS,
};

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum InputOwnershipEffect {
    InstallDriver {
        generation: SessionGeneration,
        driver_id: DriverOperationId,
    },
    ForwardInput {
        generation: SessionGeneration,
        sequence: InputSequence,
        kind: InputKind,
    },
    SendRemoteReset {
        generation: SessionGeneration,
        reset_id: RemoteResetId,
    },
    ReleaseDriver {
        generation: SessionGeneration,
        driver_id: DriverOperationId,
    },
    OwnershipChanged {
        generation: SessionGeneration,
        state: InputOwnershipState,
    },
    Fatal {
        generation: Option<SessionGeneration>,
        reason: InputOwnershipFatalReason,
    },
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct InputOwnershipEffects {
    items: [Option<InputOwnershipEffect>; MAX_INPUT_OWNERSHIP_EFFECTS],
    len: u8,
}

impl InputOwnershipEffects {
    pub const fn empty() -> Self {
        Self {
            items: [None; MAX_INPUT_OWNERSHIP_EFFECTS],
            len: 0,
        }
    }

    pub(super) const fn one(first: InputOwnershipEffect) -> Self {
        Self {
            items: [Some(first), None, None, None],
            len: 1,
        }
    }

    pub(super) const fn two(first: InputOwnershipEffect, second: InputOwnershipEffect) -> Self {
        Self {
            items: [Some(first), Some(second), None, None],
            len: 2,
        }
    }

    pub(super) const fn three(
        first: InputOwnershipEffect,
        second: InputOwnershipEffect,
        third: InputOwnershipEffect,
    ) -> Self {
        Self {
            items: [Some(first), Some(second), Some(third), None],
            len: 3,
        }
    }

    pub(super) const fn four(
        first: InputOwnershipEffect,
        second: InputOwnershipEffect,
        third: InputOwnershipEffect,
        fourth: InputOwnershipEffect,
    ) -> Self {
        Self {
            items: [Some(first), Some(second), Some(third), Some(fourth)],
            len: 4,
        }
    }

    pub const fn len(&self) -> usize {
        self.len as usize
    }

    pub const fn is_empty(&self) -> bool {
        self.len == 0
    }

    pub fn iter(&self) -> impl Iterator<Item = &InputOwnershipEffect> {
        self.items
            .iter()
            .take(self.len as usize)
            .filter_map(Option::as_ref)
    }
}
