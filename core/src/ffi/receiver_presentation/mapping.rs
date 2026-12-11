use crate::receiver_presentation::*;

use super::schema::*;
use crate::ffi::SC_API_VERSION_V1;

const EVENT_FLAGS: u32 = SC_RECEIVER_PRESENTATION_EVENT_FLAG_PRIMARY;

pub(super) fn config_from_ffi(
    input: ScReceiverPresentationConfigV1,
) -> Option<ReceiverPresentationConfig> {
    if input.input_return_supported > 1 || input.reserved_u64 != 0 {
        return None;
    }
    Some(ReceiverPresentationConfig {
        input_return_supported: input.input_return_supported != 0,
        initial_control: control_from_ffi(input.initial_control)?,
    })
}

pub(super) fn event_from_ffi(
    input: ScReceiverPresentationEventV1,
) -> Option<ReceiverPresentationEvent> {
    if input.flags & !EVENT_FLAGS != 0 || input.reserved_u64 != [0; 2] {
        return None;
    }
    let reason = reason_from_ffi(input.reason)?;
    let primary = input.flags & SC_RECEIVER_PRESENTATION_EVENT_FLAG_PRIMARY != 0;
    match input.event_type {
        SC_RECEIVER_PRESENTATION_EVENT_LISTENER_STARTING if listener_plain(input) => {
            Some(ReceiverPresentationEvent::ListenerStarting)
        }
        SC_RECEIVER_PRESENTATION_EVENT_LISTENER_LISTENING if listener_plain(input) => {
            Some(ReceiverPresentationEvent::ListenerListening)
        }
        SC_RECEIVER_PRESENTATION_EVENT_LISTENER_REBINDING
            if input.generation == 0
                && input.revision == 0
                && input.first == 0
                && input.second == 0
                && input.third == 0
                && reason == ReceiverPresentationReason::WirelessEndpointChanged =>
        {
            Some(ReceiverPresentationEvent::ListenerRebinding {
                reason,
                another_route_ready: primary,
            })
        }
        SC_RECEIVER_PRESENTATION_EVENT_LISTENER_RETRY_SCHEDULED
            if input.generation == 0
                && input.revision == 0
                && input.second == 0
                && input.third == 0
                && reason == ReceiverPresentationReason::None =>
        {
            Some(ReceiverPresentationEvent::ListenerRetryScheduled {
                delay_ms: input.first,
                another_route_ready: primary,
            })
        }
        SC_RECEIVER_PRESENTATION_EVENT_LISTENER_FAILED if listener_plain(input) => {
            Some(ReceiverPresentationEvent::ListenerFailed)
        }
        SC_RECEIVER_PRESENTATION_EVENT_ADMISSION_ACCEPTED if session_plain(input) => {
            Some(ReceiverPresentationEvent::AdmissionAccepted {
                generation: input.generation,
            })
        }
        SC_RECEIVER_PRESENTATION_EVENT_ADMISSION_AWAITING_APPROVAL if session_plain(input) => {
            Some(ReceiverPresentationEvent::AdmissionAwaitingApproval {
                generation: input.generation,
            })
        }
        SC_RECEIVER_PRESENTATION_EVENT_ADMISSION_AUTHENTICATED if session_plain(input) => {
            Some(ReceiverPresentationEvent::AdmissionAuthenticated {
                generation: input.generation,
            })
        }
        SC_RECEIVER_PRESENTATION_EVENT_ADMISSION_REJECTED if session_plain(input) => {
            Some(ReceiverPresentationEvent::AdmissionRejected {
                generation: input.generation,
            })
        }
        SC_RECEIVER_PRESENTATION_EVENT_CAPABILITY_COMMITTED
            if input.generation != 0
                && input.revision == 0
                && input.reason == 0
                && input.second == 0
                && input.third == 0
                && input.flags == 0 =>
        {
            Some(ReceiverPresentationEvent::CapabilityCommitted {
                generation: input.generation,
                projection: projection_from_ffi(input.first)?,
            })
        }
        SC_RECEIVER_PRESENTATION_EVENT_SESSION_READY if session_plain(input) => {
            Some(ReceiverPresentationEvent::SessionReady {
                generation: input.generation,
            })
        }
        SC_RECEIVER_PRESENTATION_EVENT_SESSION_CLOSED if session_plain(input) => {
            Some(ReceiverPresentationEvent::SessionClosed {
                generation: input.generation,
            })
        }
        SC_RECEIVER_PRESENTATION_EVENT_SESSION_FAILED if session_plain(input) => {
            Some(ReceiverPresentationEvent::SessionFailed {
                generation: input.generation,
            })
        }
        SC_RECEIVER_PRESENTATION_EVENT_MEDIA_CONFIGURED
            if input.generation != 0
                && input.revision == 0
                && input.reason == 0
                && input.first != 0
                && input.second != 0
                && input.third == 0
                && input.flags == 0 =>
        {
            Some(ReceiverPresentationEvent::MediaConfigured {
                generation: input.generation,
                width: input.first,
                height: input.second,
            })
        }
        SC_RECEIVER_PRESENTATION_EVENT_MEDIA_AWAITING_ANCHOR if session_reason(input) => {
            Some(ReceiverPresentationEvent::MediaAwaitingAnchor {
                generation: input.generation,
                reason,
            })
        }
        SC_RECEIVER_PRESENTATION_EVENT_MEDIA_ANCHOR_DECODED if session_plain(input) => {
            Some(ReceiverPresentationEvent::MediaAnchorDecoded {
                generation: input.generation,
            })
        }
        SC_RECEIVER_PRESENTATION_EVENT_MEDIA_ANCHOR_PRESENTED if session_plain(input) => {
            Some(ReceiverPresentationEvent::MediaAnchorPresented {
                generation: input.generation,
            })
        }
        SC_RECEIVER_PRESENTATION_EVENT_MEDIA_RECOVERY_STARTED if session_reason(input) => {
            Some(ReceiverPresentationEvent::MediaRecoveryStarted {
                generation: input.generation,
                reason,
            })
        }
        SC_RECEIVER_PRESENTATION_EVENT_MEDIA_HEALTHY
            if input.generation != 0
                && input.revision == 0
                && input.reason == 0
                && input.first == 0
                && input.second == 0
                && input.third == 0 =>
        {
            Some(ReceiverPresentationEvent::MediaHealthy {
                generation: input.generation,
                zero_copy: primary,
            })
        }
        SC_RECEIVER_PRESENTATION_EVENT_MEDIA_DEGRADED if session_reason(input) => {
            Some(ReceiverPresentationEvent::MediaDegraded {
                generation: input.generation,
                reason,
            })
        }
        SC_RECEIVER_PRESENTATION_EVENT_MEDIA_FAILED if session_reason(input) => {
            Some(ReceiverPresentationEvent::MediaFailed {
                generation: input.generation,
                reason,
            })
        }
        SC_RECEIVER_PRESENTATION_EVENT_MEDIA_PROGRESS
            if input.generation != 0
                && input.revision != 0
                && input.reason == 0
                && input.flags == 0 =>
        {
            Some(ReceiverPresentationEvent::MediaProgress {
                generation: input.generation,
                revision: input.revision,
                phase: media_phase_from_ffi(input.first)?,
                bottleneck: bottleneck_from_ffi(input.second)?,
                fatal_reason: media_fatal_from_ffi(input.third)?,
            })
        }
        SC_RECEIVER_PRESENTATION_EVENT_INPUT_LOCAL if session_plain(input) => {
            Some(ReceiverPresentationEvent::InputLocal {
                generation: input.generation,
            })
        }
        SC_RECEIVER_PRESENTATION_EVENT_INPUT_ARMING if session_plain(input) => {
            Some(ReceiverPresentationEvent::InputArming {
                generation: input.generation,
            })
        }
        SC_RECEIVER_PRESENTATION_EVENT_INPUT_REMOTE if session_plain(input) => {
            Some(ReceiverPresentationEvent::InputRemote {
                generation: input.generation,
            })
        }
        SC_RECEIVER_PRESENTATION_EVENT_INPUT_RELEASING if session_plain(input) => {
            Some(ReceiverPresentationEvent::InputReleasing {
                generation: input.generation,
            })
        }
        SC_RECEIVER_PRESENTATION_EVENT_INPUT_UNAVAILABLE if session_plain(input) => {
            Some(ReceiverPresentationEvent::InputUnavailable {
                generation: input.generation,
            })
        }
        SC_RECEIVER_PRESENTATION_EVENT_INPUT_FAILED if session_plain(input) => {
            Some(ReceiverPresentationEvent::InputFailed {
                generation: input.generation,
            })
        }
        _ => None,
    }
}

fn listener_plain(input: ScReceiverPresentationEventV1) -> bool {
    input.generation == 0
        && input.revision == 0
        && input.reason == 0
        && input.first == 0
        && input.second == 0
        && input.third == 0
        && input.flags == 0
}

fn session_plain(input: ScReceiverPresentationEventV1) -> bool {
    input.generation != 0
        && input.revision == 0
        && input.reason == 0
        && input.first == 0
        && input.second == 0
        && input.third == 0
        && input.flags == 0
}

fn session_reason(input: ScReceiverPresentationEventV1) -> bool {
    input.generation != 0
        && input.revision == 0
        && input.first == 0
        && input.second == 0
        && input.third == 0
        && input.flags == 0
}

fn control_from_ffi(value: u32) -> Option<ReceiverControlOwnership> {
    match value {
        SC_RECEIVER_PRESENTATION_CONTROL_UNAVAILABLE => Some(ReceiverControlOwnership::Unavailable),
        SC_RECEIVER_PRESENTATION_CONTROL_LOCAL => Some(ReceiverControlOwnership::Local),
        SC_RECEIVER_PRESENTATION_CONTROL_ARMING => Some(ReceiverControlOwnership::Arming),
        SC_RECEIVER_PRESENTATION_CONTROL_REMOTE => Some(ReceiverControlOwnership::Remote),
        SC_RECEIVER_PRESENTATION_CONTROL_RELEASING => Some(ReceiverControlOwnership::Releasing),
        _ => None,
    }
}

fn reason_from_ffi(value: u32) -> Option<ReceiverPresentationReason> {
    match value {
        SC_RECEIVER_PRESENTATION_REASON_NONE => Some(ReceiverPresentationReason::None),
        SC_RECEIVER_PRESENTATION_REASON_WIRELESS_ENDPOINT_CHANGED => {
            Some(ReceiverPresentationReason::WirelessEndpointChanged)
        }
        SC_RECEIVER_PRESENTATION_REASON_LISTENER_RETRY => {
            Some(ReceiverPresentationReason::ListenerRetry)
        }
        SC_RECEIVER_PRESENTATION_REASON_LISTENER_BIND_FAILED => {
            Some(ReceiverPresentationReason::ListenerBindFailed)
        }
        SC_RECEIVER_PRESENTATION_REASON_DECODER_BACKLOG => {
            Some(ReceiverPresentationReason::DecoderBacklog)
        }
        SC_RECEIVER_PRESENTATION_REASON_DECODER_INPUT_FAILURE => {
            Some(ReceiverPresentationReason::DecoderInputFailure)
        }
        SC_RECEIVER_PRESENTATION_REASON_DECODER_FATAL => {
            Some(ReceiverPresentationReason::DecoderFatal)
        }
        SC_RECEIVER_PRESENTATION_REASON_DECODER_REBUILD_FAILED => {
            Some(ReceiverPresentationReason::DecoderRebuildFailed)
        }
        SC_RECEIVER_PRESENTATION_REASON_UDP_FALLBACK => {
            Some(ReceiverPresentationReason::UdpFallback)
        }
        SC_RECEIVER_PRESENTATION_REASON_SESSION_CLOSED => {
            Some(ReceiverPresentationReason::SessionClosed)
        }
        SC_RECEIVER_PRESENTATION_REASON_SESSION_FAILED => {
            Some(ReceiverPresentationReason::SessionFailed)
        }
        SC_RECEIVER_PRESENTATION_REASON_SOFTWARE_VIDEO_PATH => {
            Some(ReceiverPresentationReason::SoftwareVideoPath)
        }
        SC_RECEIVER_PRESENTATION_REASON_INPUT_FAILURE => {
            Some(ReceiverPresentationReason::InputFailure)
        }
        SC_RECEIVER_PRESENTATION_REASON_APPROVAL_REJECTED => {
            Some(ReceiverPresentationReason::ApprovalRejected)
        }
        _ => None,
    }
}

fn projection_from_ffi(value: u32) -> Option<ReceiverProjectionMode> {
    match value {
        SC_RECEIVER_PRESENTATION_PROJECTION_EXTEND => Some(ReceiverProjectionMode::Extend),
        SC_RECEIVER_PRESENTATION_PROJECTION_MIRROR => Some(ReceiverProjectionMode::Mirror),
        SC_RECEIVER_PRESENTATION_PROJECTION_PRIMARY => Some(ReceiverProjectionMode::Primary),
        _ => None,
    }
}

fn media_phase_from_ffi(value: u32) -> Option<ReceiverMediaProgressPhase> {
    match value {
        1 => Some(ReceiverMediaProgressPhase::AwaitingAnchor),
        2 => Some(ReceiverMediaProgressPhase::Active),
        3 => Some(ReceiverMediaProgressPhase::Recovering),
        4 => Some(ReceiverMediaProgressPhase::Fatal),
        _ => None,
    }
}

fn bottleneck_from_ffi(value: u32) -> Option<ReceiverMediaBottleneck> {
    match value {
        0 => Some(ReceiverMediaBottleneck::None),
        1 => Some(ReceiverMediaBottleneck::AwaitingAnchor),
        2 => Some(ReceiverMediaBottleneck::DecoderSubmit),
        3 => Some(ReceiverMediaBottleneck::DecoderOutput),
        4 => Some(ReceiverMediaBottleneck::RenderCalled),
        5 => Some(ReceiverMediaBottleneck::Presented),
        6 => Some(ReceiverMediaBottleneck::Fatal),
        _ => None,
    }
}

fn media_fatal_from_ffi(value: u32) -> Option<ReceiverMediaFatalReason> {
    match value {
        0 => Some(ReceiverMediaFatalReason::None),
        1 => Some(ReceiverMediaFatalReason::Decoder),
        2 => Some(ReceiverMediaFatalReason::Renderer),
        3 => Some(ReceiverMediaFatalReason::Surface),
        4 => Some(ReceiverMediaFatalReason::Internal),
        _ => None,
    }
}

pub(super) fn snapshot_to_ffi(
    value: ReceiverPresentationSnapshot,
    struct_size: u32,
) -> ScReceiverPresentationSnapshotV1 {
    let flags = (u32::from(value.listener_ready) * SC_RECEIVER_PRESENTATION_FLAG_LISTENER_READY)
        | (u32::from(value.anchor_decoded) * SC_RECEIVER_PRESENTATION_FLAG_ANCHOR_DECODED)
        | (u32::from(value.anchor_presented) * SC_RECEIVER_PRESENTATION_FLAG_ANCHOR_PRESENTED)
        | (u32::from(value.shows_video) * SC_RECEIVER_PRESENTATION_FLAG_SHOWS_VIDEO)
        | (u32::from(value.output_path_known) * SC_RECEIVER_PRESENTATION_FLAG_OUTPUT_PATH_KNOWN)
        | (u32::from(value.software_video_path)
            * SC_RECEIVER_PRESENTATION_FLAG_SOFTWARE_VIDEO_PATH)
        | (u32::from(value.input_return_supported)
            * SC_RECEIVER_PRESENTATION_FLAG_INPUT_RETURN_SUPPORTED);
    ScReceiverPresentationSnapshotV1 {
        struct_size,
        api_version: SC_API_VERSION_V1,
        phase: value.phase as u32,
        control: value.control as u32,
        tone: value.tone as u32,
        reason: value.reason as u32,
        action: value.action as u32,
        notice_reason: value.notice_reason as u32,
        notice_action: value.notice_action as u32,
        projection: value.projection as u32,
        media_progress_phase: value.media_progress_phase as u32,
        media_bottleneck: value.media_bottleneck as u32,
        media_fatal_reason: value.media_fatal_reason as u32,
        flags,
        generation: value.generation,
        progress_revision: value.progress_revision,
        video_width: value.video_width,
        video_height: value.video_height,
        retry_delay_ms: value.retry_delay_ms,
        reserved: 0,
        reserved_u64: [0; 3],
    }
}

pub(super) fn update_to_ffi(
    value: ReceiverPresentationUpdate,
    struct_size: u32,
) -> ScReceiverPresentationUpdateV1 {
    ScReceiverPresentationUpdateV1 {
        struct_size,
        api_version: SC_API_VERSION_V1,
        accepted: u32::from(value.accepted),
        changed: u32::from(value.changed),
        rejection: value.rejection as u32,
        reserved: 0,
        snapshot: snapshot_to_ffi(
            value.snapshot,
            std::mem::size_of::<ScReceiverPresentationSnapshotV1>() as u32,
        ),
    }
}
