use std::io;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Mutex};

use super::artifacts::Artifacts;
use super::types::{DriverConfig, DriverError, DriverOutput, PeerInfo, Role, UiEvent};
use crate::capabilities::Capabilities;
use crate::credentials::{Credentials, Identity};
use superconnect_core::admission::{OwnerId, ScAdmission};
use superconnect_core::secure_connection::{ScSecureConnection, SecureConnectionConfig};
use superconnect_core::session::{
    ArtifactId, BoundedPeerIdentity, SessionConfig, SessionEvent, SessionGeneration, SessionOrigin,
    TimerToken,
};

pub type AdmissionPool = Arc<Mutex<ScAdmission>>;

pub struct SessionDriver {
    pub(super) config: DriverConfig,
    pub(super) connection: ScSecureConnection,
    pub(super) identity: Arc<Identity>,
    pub(super) credentials: Arc<Credentials>,
    pub(super) admission: AdmissionPool,
    pub(super) owner: OwnerId,
    pub(super) artifacts: Artifacts,
    pub(super) peer: Option<PeerInfo>,
    pub(super) peer_key: Option<ArtifactId>,
    pub(super) pending_open: Option<(u64, String, ArtifactId)>,
    pub(super) pending_approval: Option<(SessionGeneration, u64)>,
    pub(super) pair_secret: Option<ArtifactId>,
    pub(super) responder_challenge: Option<ArtifactId>,
    pub(super) initiator_challenge: Option<ArtifactId>,
    pub(super) capabilities: Option<Capabilities>,
    pub(super) capability_operation: Option<u64>,
    pub(super) capability_connected: bool,
    pub(super) started: bool,
    pub(super) admission_accepted: bool,
    pub(super) close_requested: bool,
    pub(super) terminal: bool,
    pub(super) events: Vec<UiEvent>,
    pub(super) error: Option<DriverError>,
    pub(super) last_frame_processed: bool,
    pub(super) current_handshake_timer: Option<TimerToken>,
}

impl SessionDriver {
    pub fn new(
        config: DriverConfig,
        identity: Arc<Identity>,
        credentials: Arc<Credentials>,
        admission: AdmissionPool,
    ) -> Result<Self, DriverError> {
        if config.generation.get() == 0
            || config.first_operation_id == 0
            || config.device_name.is_empty()
            || config.device_name.len() > 128
            || config.device_name.chars().any(char::is_control)
        {
            return Err(DriverError::InvalidConfiguration);
        }
        let owner = next_owner_id()?;
        let local_identity = BoundedPeerIdentity::new(identity.peer_id().as_bytes())
            .map_err(|_| DriverError::InvalidConfiguration)?;
        let enrollment_key = ArtifactId::new(1).ok_or(DriverError::InvalidConfiguration)?;
        let session = SessionConfig::new(
            config.generation,
            config.role.side(),
            config.role.media_role(),
            SessionOrigin::MutualAuthenticationRequired,
            local_identity,
            enrollment_key,
            config.first_operation_id,
        )
        .map_err(|_| DriverError::InvalidConfiguration)?;
        let secure =
            SecureConnectionConfig::new(session).map_err(|_| DriverError::InvalidConfiguration)?;
        Ok(Self {
            config,
            connection: ScSecureConnection::new(secure),
            identity,
            credentials,
            admission,
            owner,
            artifacts: Artifacts::default(),
            peer: None,
            peer_key: None,
            pending_open: None,
            pending_approval: None,
            pair_secret: None,
            responder_challenge: None,
            initiator_challenge: None,
            capabilities: None,
            capability_operation: None,
            capability_connected: false,
            started: false,
            admission_accepted: false,
            close_requested: false,
            terminal: false,
            events: Vec::new(),
            error: None,
            last_frame_processed: false,
            current_handshake_timer: None,
        })
    }

    /// Call only after the native transport has opened. The driver completes Core's
    /// OpenTransport effect from that observed fact before sending HELLO.
    pub fn start<W>(&mut self, mut write: W) -> DriverOutput
    where
        W: FnMut(&[u8]) -> io::Result<()>,
    {
        self.begin_call();
        if self.started {
            self.report_error(DriverError::AlreadyStarted);
            return self.finish_call(false);
        }
        self.started = true;
        if self.config.role == Role::Receiver && !self.accept_connection(&mut write) {
            return self.finish_call(false);
        }
        let effects = self.connection.apply(
            superconnect_core::secure_connection::SecureConnectionEvent::Session(
                SessionEvent::Start {
                    generation: self.config.generation,
                },
            ),
        );
        self.execute_effects(effects, &mut write);
        self.finish_call(false)
    }

    /// Consume at most one complete frame. After handling its events, call receive(&[])
    /// until inbound_frame_processed is false to advance buffered socket data safely.
    pub fn receive<W>(&mut self, bytes: &[u8], mut write: W) -> DriverOutput
    where
        W: FnMut(&[u8]) -> io::Result<()>,
    {
        self.begin_call();
        if !self.started {
            self.report_error(DriverError::NotStarted);
            return self.finish_call(false);
        }
        self.receive_one(bytes, &mut write);
        let processed = self.last_frame_processed;
        self.finish_call(processed)
    }

    pub fn approve_pairing<W>(
        &mut self,
        generation: SessionGeneration,
        operation: u64,
        approved: bool,
        mut write: W,
    ) -> DriverOutput
    where
        W: FnMut(&[u8]) -> io::Result<()>,
    {
        self.begin_call();
        if self.pending_approval != Some((generation, operation))
            || generation != self.config.generation
        {
            self.report_error(DriverError::StaleApproval);
            return self.finish_call(false);
        }
        self.pending_approval = None;
        self.dispatch_session(
            SessionEvent::EnrollmentApproved {
                generation,
                operation: superconnect_core::session::OperationId::new(operation)
                    .expect("approval operation is nonzero"),
                approved,
            },
            &mut write,
        );
        self.finish_call(false)
    }

    pub fn handshake_timeout<W>(
        &mut self,
        generation: SessionGeneration,
        token: TimerToken,
        mut write: W,
    ) -> DriverOutput
    where
        W: FnMut(&[u8]) -> io::Result<()>,
    {
        self.begin_call();
        if generation == self.config.generation {
            self.dispatch_session(SessionEvent::TimerFired { generation, token }, &mut write);
        }
        self.finish_call(false)
    }

    pub fn admission_timeout<W>(&mut self, token: u64, mut write: W) -> DriverOutput
    where
        W: FnMut(&[u8]) -> io::Result<()>,
    {
        self.begin_call();
        self.admission_timer_fired(token, &mut write);
        self.finish_call(false)
    }

    pub fn graceful_close<W>(&mut self, mut write: W) -> DriverOutput
    where
        W: FnMut(&[u8]) -> io::Result<()>,
    {
        self.begin_call();
        if !self.started {
            self.report_error(DriverError::NotStarted);
        } else {
            if self.is_ready() {
                self.send_bye(&mut write);
            }
            self.dispatch_session(
                SessionEvent::CloseRequested {
                    generation: self.config.generation,
                },
                &mut write,
            );
        }
        self.finish_call(false)
    }

    /// Report the native socket's actual close completion after CloseTransport.
    pub fn transport_closed<W>(&mut self, mut write: W) -> DriverOutput
    where
        W: FnMut(&[u8]) -> io::Result<()>,
    {
        self.begin_call();
        if self.started {
            self.dispatch_session(
                SessionEvent::TransportClosed {
                    generation: self.config.generation,
                },
                &mut write,
            );
        }
        self.finish_call(false)
    }

    pub fn transport_failed<W>(&mut self, mut write: W) -> DriverOutput
    where
        W: FnMut(&[u8]) -> io::Result<()>,
    {
        self.begin_call();
        if self.started {
            self.dispatch_session(
                SessionEvent::TransportFailed {
                    generation: self.config.generation,
                },
                &mut write,
            );
        }
        self.finish_call(false)
    }

    pub fn send_video<W>(
        &mut self,
        meta: superconnect_core::wire::VideoFrameMeta,
        annex_b: &[u8],
        mut write: W,
    ) -> DriverOutput
    where
        W: FnMut(&[u8]) -> io::Result<()>,
    {
        self.begin_call();
        self.send_video_inner(meta, annex_b, &mut write);
        self.finish_call(false)
    }

    pub fn send_video_config<W>(
        &mut self,
        config: superconnect_core::media_recovery::VideoConfigWireV1,
        mut write: W,
    ) -> DriverOutput
    where
        W: FnMut(&[u8]) -> io::Result<()>,
    {
        self.begin_call();
        self.send_video_config_inner(config, &mut write);
        self.finish_call(false)
    }

    pub fn send_ping<W>(&mut self, sequence: u64, t0: Option<u64>, mut write: W) -> DriverOutput
    where
        W: FnMut(&[u8]) -> io::Result<()>,
    {
        self.begin_call();
        self.send_ping_inner(sequence, t0, &mut write);
        self.finish_call(false)
    }

    /// Send the canonical Core progress snapshot produced by the Linux Receiver owner.
    /// This method forwards supplied facts; it does not infer DecoderOutput, RenderCalled or Presented.
    pub fn send_receiver_progress<W>(
        &mut self,
        progress: superconnect_core::receiver_progress::ReceiverProgressWireV1,
        mut write: W,
    ) -> DriverOutput
    where
        W: FnMut(&[u8]) -> io::Result<()>,
    {
        self.begin_call();
        self.send_receiver_progress_inner(progress, &mut write);
        self.finish_call(false)
    }

    pub fn request_keyframe<W>(
        &mut self,
        reason: superconnect_core::media_recovery::KeyframeRequestReasonV1,
        mut write: W,
    ) -> DriverOutput
    where
        W: FnMut(&[u8]) -> io::Result<()>,
    {
        self.begin_call();
        self.send_keyframe_request(reason, &mut write);
        self.finish_call(false)
    }

    pub fn is_ready(&self) -> bool {
        matches!(
            self.connection.session_phase(),
            superconnect_core::session::SessionPhase::Ready
                | superconnect_core::session::SessionPhase::Streaming
        ) && self.connection.records_active()
    }

    pub fn is_closed(&self) -> bool {
        self.close_requested
            || self.terminal
            || matches!(
                self.connection.session_phase(),
                superconnect_core::session::SessionPhase::Closed
                    | superconnect_core::session::SessionPhase::Fatal
            )
    }

    pub fn peer_info(&self) -> Option<&PeerInfo> {
        self.peer.as_ref()
    }

    pub fn generation(&self) -> SessionGeneration {
        self.config.generation
    }

    fn begin_call(&mut self) {
        self.events.clear();
        self.error = None;
        self.last_frame_processed = false;
    }

    fn finish_call(&mut self, processed: bool) -> DriverOutput {
        DriverOutput {
            events: core::mem::take(&mut self.events),
            inbound_frame_processed: processed,
            error: self.error.take(),
        }
    }

    pub(super) fn report_error(&mut self, error: DriverError) {
        if self.error.is_none() {
            self.error = Some(error);
        }
        self.events.push(UiEvent::Error(error));
    }
}

impl Drop for SessionDriver {
    fn drop(&mut self) {
        if self.admission_accepted && !self.terminal {
            if let Ok(mut owner) = self.admission.lock() {
                owner.apply(superconnect_core::admission::AdmissionEvent::Closed {
                    owner: self.owner,
                });
            }
        }
        self.artifacts.wipe();
    }
}

static NEXT_OWNER_ID: AtomicU64 = AtomicU64::new(1);

fn next_owner_id() -> Result<OwnerId, DriverError> {
    let value = NEXT_OWNER_ID
        .fetch_update(Ordering::Relaxed, Ordering::Relaxed, |current| {
            current.checked_add(1)
        })
        .map_err(|_| DriverError::InvalidConfiguration)?;
    Ok(OwnerId::new(value))
}
