use super::types::{
    ListenerBindAttemptId, ListenerEndpointGeneration, ListenerRoute, ListenerStatus,
    ListenerTimerToken,
};

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum ListenerEffect {
    StartListener {
        route: ListenerRoute,
        endpoint_generation: Option<ListenerEndpointGeneration>,
        attempt: ListenerBindAttemptId,
    },
    StopListener {
        route: ListenerRoute,
        attempt: ListenerBindAttemptId,
    },
    ArmTimer {
        route: ListenerRoute,
        token: ListenerTimerToken,
        delay_ms: u64,
    },
    CancelTimer {
        route: ListenerRoute,
        token: ListenerTimerToken,
    },
    Status {
        route: Option<ListenerRoute>,
        status: ListenerStatus,
        endpoint_generation: Option<ListenerEndpointGeneration>,
        attempt: Option<ListenerBindAttemptId>,
        retry_token: Option<ListenerTimerToken>,
        delay_ms: u64,
        backoff_step: usize,
    },
}
