use super::types::{
    DialAttemptId, DiscoveryGeneration, DriverRoute, EndpointId, PathGeneration, RecoveryReason,
    SessionGeneration, TerminalReason, TimerKind, TimerToken,
};

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum ConnectionEffect {
    RefreshDiscovery {
        generation: DiscoveryGeneration,
    },
    WaitForPath {
        after_generation: PathGeneration,
    },
    Dial {
        attempt: DialAttemptId,
        endpoint: EndpointId,
        route: DriverRoute,
    },
    CancelAttempt {
        attempt: DialAttemptId,
    },
    ArmTimer {
        token: TimerToken,
        kind: TimerKind,
        delay_ms: u64,
    },
    CancelTimer {
        token: TimerToken,
    },
    CloseSession {
        session: SessionGeneration,
    },
    NotifyRecovering {
        reason: RecoveryReason,
    },
    NotifyConnected {
        session: SessionGeneration,
    },
    NotifyTerminal {
        reason: TerminalReason,
    },
}
