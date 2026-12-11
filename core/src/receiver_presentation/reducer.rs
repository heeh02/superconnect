use super::*;

#[derive(Debug, PartialEq, Eq)]
pub struct ScReceiverPresentation {
    value: ReceiverPresentationSnapshot,
}

impl ScReceiverPresentation {
    pub fn new(
        config: ReceiverPresentationConfig,
    ) -> Result<Self, ReceiverPresentationConfigError> {
        if !config.input_return_supported
            && config.initial_control != ReceiverControlOwnership::Unavailable
        {
            return Err(ReceiverPresentationConfigError::UnsupportedInitialControl);
        }
        Ok(Self {
            value: ReceiverPresentationSnapshot {
                phase: ReceiverPresentationPhase::Idle,
                control: config.initial_control,
                tone: ReceiverPresentationTone::Neutral,
                reason: ReceiverPresentationReason::None,
                action: ReceiverPresentationAction::None,
                notice_reason: ReceiverPresentationReason::None,
                notice_action: ReceiverPresentationAction::None,
                projection: ReceiverProjectionMode::Extend,
                media_progress_phase: ReceiverMediaProgressPhase::AwaitingAnchor,
                media_bottleneck: ReceiverMediaBottleneck::AwaitingAnchor,
                media_fatal_reason: ReceiverMediaFatalReason::None,
                generation: 0,
                progress_revision: 0,
                video_width: 0,
                video_height: 0,
                retry_delay_ms: 0,
                listener_ready: false,
                anchor_decoded: false,
                anchor_presented: false,
                shows_video: false,
                output_path_known: false,
                software_video_path: false,
                input_return_supported: config.input_return_supported,
            },
        })
    }

    pub const fn snapshot(&self) -> ReceiverPresentationSnapshot {
        self.value
    }

    pub fn apply(&mut self, event: ReceiverPresentationEvent) -> ReceiverPresentationUpdate {
        let before = self.value;
        let rejection = self.apply_owned(event);
        self.refresh_derived();
        debug_assert!(self.invariants_hold());
        ReceiverPresentationUpdate {
            accepted: rejection == ReceiverPresentationRejection::None,
            changed: rejection == ReceiverPresentationRejection::None && before != self.value,
            rejection,
            snapshot: self.value,
        }
    }

    fn apply_owned(&mut self, event: ReceiverPresentationEvent) -> ReceiverPresentationRejection {
        if let Some(generation) = event.generation() {
            if generation == 0 {
                return ReceiverPresentationRejection::InvalidGeneration;
            }
            if !matches!(event, ReceiverPresentationEvent::AdmissionAccepted { .. })
                && generation != self.value.generation
            {
                return ReceiverPresentationRejection::StaleGeneration;
            }
        }
        match event {
            ReceiverPresentationEvent::ListenerStarting => self.listener_starting(),
            ReceiverPresentationEvent::ListenerListening => self.listener_listening(),
            ReceiverPresentationEvent::ListenerRebinding {
                reason,
                another_route_ready,
            } => self.listener_interrupted(
                reason,
                ReceiverPresentationAction::RebindWirelessListener,
                another_route_ready,
            ),
            ReceiverPresentationEvent::ListenerRetryScheduled {
                delay_ms,
                another_route_ready,
            } => {
                self.value.retry_delay_ms = delay_ms;
                self.listener_interrupted(
                    ReceiverPresentationReason::ListenerRetry,
                    ReceiverPresentationAction::RetryListener,
                    another_route_ready,
                );
            }
            ReceiverPresentationEvent::ListenerFailed => self.listener_failed(),
            ReceiverPresentationEvent::AdmissionAccepted { generation } => {
                if (self.value.generation != 0 && self.value.anchor_decoded)
                    || generation < self.value.generation
                {
                    return ReceiverPresentationRejection::ActiveOwner;
                }
                self.reset_session();
                self.value.generation = generation;
                self.value.phase = ReceiverPresentationPhase::Authenticating;
                self.clear_reason();
            }
            ReceiverPresentationEvent::AdmissionAwaitingApproval { .. } => {
                self.value.phase = ReceiverPresentationPhase::AwaitingApproval;
                self.clear_reason();
            }
            ReceiverPresentationEvent::AdmissionAuthenticated { .. } => {
                self.value.phase = ReceiverPresentationPhase::Authenticating;
                self.clear_reason();
            }
            ReceiverPresentationEvent::AdmissionRejected { .. } => {
                self.reset_to_listener(ReceiverPresentationReason::ApprovalRejected);
            }
            ReceiverPresentationEvent::CapabilityCommitted { projection, .. } => {
                self.value.projection = projection;
                self.value.phase = ReceiverPresentationPhase::PreparingMedia;
                self.clear_reason();
            }
            ReceiverPresentationEvent::SessionReady { .. } => {
                self.value.phase = ReceiverPresentationPhase::PreparingMedia;
                self.clear_reason();
            }
            ReceiverPresentationEvent::SessionClosed { .. } => {
                self.reset_to_listener(ReceiverPresentationReason::SessionClosed);
            }
            ReceiverPresentationEvent::SessionFailed { .. } => {
                self.reset_session_media();
                self.value.phase = ReceiverPresentationPhase::Failed;
                self.set_reason(
                    ReceiverPresentationReason::SessionFailed,
                    ReceiverPresentationAction::None,
                );
            }
            ReceiverPresentationEvent::MediaConfigured { width, height, .. } => {
                if width == 0 || height == 0 {
                    return ReceiverPresentationRejection::InvalidMediaFact;
                }
                self.value.video_width = width;
                self.value.video_height = height;
                self.reset_anchor();
                self.value.phase = ReceiverPresentationPhase::AwaitingAnchor;
                self.set_reason(
                    ReceiverPresentationReason::None,
                    ReceiverPresentationAction::RequestAnchor,
                );
            }
            ReceiverPresentationEvent::MediaAwaitingAnchor { reason, .. } => {
                self.reset_anchor();
                self.value.phase = ReceiverPresentationPhase::AwaitingAnchor;
                self.set_reason(reason, ReceiverPresentationAction::RequestAnchor);
            }
            ReceiverPresentationEvent::MediaAnchorDecoded { .. } => {
                self.value.anchor_decoded = true;
                self.value.media_progress_phase = ReceiverMediaProgressPhase::Active;
                self.value.phase = if self.value.software_video_path {
                    ReceiverPresentationPhase::Degraded
                } else {
                    ReceiverPresentationPhase::Streaming
                };
                self.clear_reason();
            }
            ReceiverPresentationEvent::MediaAnchorPresented { .. } => {
                self.value.anchor_decoded = true;
                self.value.anchor_presented = true;
                self.value.media_progress_phase = ReceiverMediaProgressPhase::Active;
                self.value.phase = ReceiverPresentationPhase::Streaming;
                self.clear_reason();
            }
            ReceiverPresentationEvent::MediaRecoveryStarted { reason, .. } => {
                self.value.media_progress_phase = ReceiverMediaProgressPhase::Recovering;
                self.value.phase = ReceiverPresentationPhase::Recovering;
                self.set_reason(reason, Self::recovery_action(reason));
            }
            ReceiverPresentationEvent::MediaHealthy { zero_copy, .. } => {
                self.value.output_path_known = true;
                self.value.software_video_path = !zero_copy;
                if self.value.media_progress_phase == ReceiverMediaProgressPhase::Active {
                    self.value.phase = if zero_copy {
                        ReceiverPresentationPhase::Streaming
                    } else {
                        ReceiverPresentationPhase::Degraded
                    };
                }
            }
            ReceiverPresentationEvent::MediaDegraded { reason, .. } => {
                self.value.output_path_known = true;
                self.value.software_video_path = true;
                self.value.phase = ReceiverPresentationPhase::Degraded;
                self.set_reason(reason, Self::recovery_action(reason));
            }
            ReceiverPresentationEvent::MediaFailed { reason, .. } => {
                self.reset_anchor();
                self.value.media_progress_phase = ReceiverMediaProgressPhase::Fatal;
                self.value.phase = ReceiverPresentationPhase::Failed;
                self.set_reason(reason, ReceiverPresentationAction::None);
            }
            ReceiverPresentationEvent::MediaProgress {
                revision,
                phase,
                bottleneck,
                fatal_reason,
                ..
            } => {
                if revision == 0 || revision <= self.value.progress_revision {
                    return ReceiverPresentationRejection::StaleProgressRevision;
                }
                if (phase == ReceiverMediaProgressPhase::Fatal)
                    != (bottleneck == ReceiverMediaBottleneck::Fatal
                        && fatal_reason != ReceiverMediaFatalReason::None)
                {
                    return ReceiverPresentationRejection::InvalidMediaFact;
                }
                self.value.progress_revision = revision;
                self.value.media_progress_phase = phase;
                self.value.media_bottleneck = bottleneck;
                self.value.media_fatal_reason = fatal_reason;
                self.project_media_progress(phase);
            }
            ReceiverPresentationEvent::InputLocal { .. } => {
                self.value.control = if self.value.input_return_supported {
                    ReceiverControlOwnership::Local
                } else {
                    ReceiverControlOwnership::Unavailable
                };
            }
            ReceiverPresentationEvent::InputArming { .. } => {
                if !self.input_can_change() {
                    return ReceiverPresentationRejection::UnsupportedInput;
                }
                self.value.control = ReceiverControlOwnership::Arming;
            }
            ReceiverPresentationEvent::InputRemote { .. } => {
                if !self.input_can_change() {
                    return ReceiverPresentationRejection::UnsupportedInput;
                }
                self.value.control = ReceiverControlOwnership::Remote;
            }
            ReceiverPresentationEvent::InputReleasing { .. } => {
                if !self.value.input_return_supported {
                    return ReceiverPresentationRejection::UnsupportedInput;
                }
                self.value.control = ReceiverControlOwnership::Releasing;
            }
            ReceiverPresentationEvent::InputUnavailable { .. } => {
                self.value.control = ReceiverControlOwnership::Unavailable;
            }
            ReceiverPresentationEvent::InputFailed { .. } => {
                self.value.control = if self.value.input_return_supported {
                    ReceiverControlOwnership::Local
                } else {
                    ReceiverControlOwnership::Unavailable
                };
                if self.value.phase != ReceiverPresentationPhase::Failed {
                    self.value.phase = ReceiverPresentationPhase::Degraded;
                    self.set_reason(
                        ReceiverPresentationReason::InputFailure,
                        ReceiverPresentationAction::None,
                    );
                }
            }
        }
        ReceiverPresentationRejection::None
    }

    fn listener_starting(&mut self) {
        self.value.listener_ready = false;
        if self.value.generation == 0 {
            self.value.phase = ReceiverPresentationPhase::Listening;
        }
    }

    fn listener_listening(&mut self) {
        self.value.listener_ready = true;
        self.value.retry_delay_ms = 0;
        self.value.notice_reason = ReceiverPresentationReason::None;
        self.value.notice_action = ReceiverPresentationAction::None;
        if self.value.generation == 0 {
            self.value.phase = ReceiverPresentationPhase::Listening;
            self.clear_reason();
        }
    }

    fn listener_interrupted(
        &mut self,
        reason: ReceiverPresentationReason,
        action: ReceiverPresentationAction,
        another_route_ready: bool,
    ) {
        self.value.listener_ready = another_route_ready;
        self.value.notice_reason = reason;
        self.value.notice_action = action;
        if self.value.generation == 0 {
            self.value.phase = ReceiverPresentationPhase::Recovering;
            self.set_reason(reason, action);
        }
    }

    fn listener_failed(&mut self) {
        self.value.listener_ready = false;
        if self.value.generation != 0 {
            self.value.notice_reason = ReceiverPresentationReason::ListenerBindFailed;
            self.value.notice_action = ReceiverPresentationAction::RetryListener;
        } else {
            self.value.phase = ReceiverPresentationPhase::Failed;
            self.set_reason(
                ReceiverPresentationReason::ListenerBindFailed,
                ReceiverPresentationAction::RetryListener,
            );
        }
    }

    fn reset_to_listener(&mut self, reason: ReceiverPresentationReason) {
        self.reset_session();
        self.value.phase = if self.value.listener_ready {
            ReceiverPresentationPhase::Listening
        } else {
            ReceiverPresentationPhase::Recovering
        };
        let action = if self.value.listener_ready {
            ReceiverPresentationAction::ResumeListening
        } else {
            ReceiverPresentationAction::RetryListener
        };
        self.set_reason(reason, action);
    }

    fn reset_session(&mut self) {
        self.value.generation = 0;
        self.value.projection = ReceiverProjectionMode::Extend;
        self.reset_session_media();
    }

    fn reset_session_media(&mut self) {
        self.value.video_width = 0;
        self.value.video_height = 0;
        self.value.progress_revision = 0;
        self.value.output_path_known = false;
        self.value.software_video_path = false;
        self.value.media_progress_phase = ReceiverMediaProgressPhase::AwaitingAnchor;
        self.value.media_bottleneck = ReceiverMediaBottleneck::AwaitingAnchor;
        self.value.media_fatal_reason = ReceiverMediaFatalReason::None;
        self.reset_anchor();
    }

    fn reset_anchor(&mut self) {
        self.value.anchor_decoded = false;
        self.value.anchor_presented = false;
        self.value.control = ReceiverControlOwnership::Unavailable;
    }

    fn clear_reason(&mut self) {
        self.set_reason(
            ReceiverPresentationReason::None,
            ReceiverPresentationAction::None,
        );
    }

    fn set_reason(
        &mut self,
        reason: ReceiverPresentationReason,
        action: ReceiverPresentationAction,
    ) {
        self.value.reason = reason;
        self.value.action = action;
    }

    fn input_can_change(&self) -> bool {
        self.value.input_return_supported && self.value.anchor_decoded
    }

    fn recovery_action(reason: ReceiverPresentationReason) -> ReceiverPresentationAction {
        match reason {
            ReceiverPresentationReason::DecoderFatal
            | ReceiverPresentationReason::DecoderRebuildFailed => {
                ReceiverPresentationAction::RebuildDecoderAndRequestAnchor
            }
            ReceiverPresentationReason::UdpFallback => {
                ReceiverPresentationAction::FallBackToReliableTransport
            }
            _ => ReceiverPresentationAction::RequestAnchor,
        }
    }

    fn project_media_progress(&mut self, phase: ReceiverMediaProgressPhase) {
        match phase {
            ReceiverMediaProgressPhase::AwaitingAnchor => {
                self.reset_anchor();
                self.value.phase = ReceiverPresentationPhase::AwaitingAnchor;
                self.set_reason(
                    ReceiverPresentationReason::None,
                    ReceiverPresentationAction::RequestAnchor,
                );
            }
            ReceiverMediaProgressPhase::Active => {
                self.value.anchor_decoded = true;
                self.value.phase = if self.value.software_video_path {
                    ReceiverPresentationPhase::Degraded
                } else {
                    ReceiverPresentationPhase::Streaming
                };
                self.clear_reason();
            }
            ReceiverMediaProgressPhase::Recovering => {
                self.value.phase = ReceiverPresentationPhase::Recovering;
                self.set_reason(
                    ReceiverPresentationReason::DecoderBacklog,
                    ReceiverPresentationAction::RequestAnchor,
                );
            }
            ReceiverMediaProgressPhase::Fatal => {
                self.reset_anchor();
                self.value.phase = ReceiverPresentationPhase::Failed;
                self.set_reason(
                    ReceiverPresentationReason::DecoderFatal,
                    ReceiverPresentationAction::None,
                );
            }
        }
    }

    fn refresh_derived(&mut self) {
        self.value.shows_video = self.value.generation > 0
            && self.value.anchor_decoded
            && self.value.phase != ReceiverPresentationPhase::Failed;
        self.value.tone = match self.value.phase {
            ReceiverPresentationPhase::Idle => ReceiverPresentationTone::Neutral,
            ReceiverPresentationPhase::Listening if self.value.listener_ready => {
                ReceiverPresentationTone::Success
            }
            ReceiverPresentationPhase::Listening => ReceiverPresentationTone::Neutral,
            ReceiverPresentationPhase::Authenticating
            | ReceiverPresentationPhase::PreparingMedia
            | ReceiverPresentationPhase::Degraded => ReceiverPresentationTone::Busy,
            ReceiverPresentationPhase::AwaitingApproval
            | ReceiverPresentationPhase::AwaitingAnchor
            | ReceiverPresentationPhase::Recovering => ReceiverPresentationTone::Waiting,
            ReceiverPresentationPhase::Streaming => ReceiverPresentationTone::Success,
            ReceiverPresentationPhase::Failed => ReceiverPresentationTone::Failure,
        };
    }

    pub fn invariants_hold(&self) -> bool {
        let value = self.value;
        (value.generation != 0 || !value.anchor_decoded)
            && (!value.anchor_presented || value.anchor_decoded)
            && (!value.shows_video
                || (value.generation != 0
                    && value.anchor_decoded
                    && value.phase != ReceiverPresentationPhase::Failed))
            && (value.input_return_supported
                || value.control == ReceiverControlOwnership::Unavailable)
            && (value.media_progress_phase == ReceiverMediaProgressPhase::Fatal
                || value.media_fatal_reason == ReceiverMediaFatalReason::None)
    }
}
