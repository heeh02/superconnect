mod session;

use std::{
    net::SocketAddr,
    sync::{
        atomic::{AtomicBool, AtomicU64, Ordering},
        mpsc::{self, SyncSender, TrySendError},
        Arc, Mutex,
    },
    thread::{self, JoinHandle},
    time::{Duration, Instant},
};

use super::types::{DecodedFrame, Generation, OperationId, RuntimeEvent, StreamMetrics};
use crate::{
    credentials::{Credentials, Identity},
    session::{AdmissionPool, Role},
};
use superconnect_transport::{
    AddressPolicy, CancelToken, ConnectOptions, ListenerOptions, StreamOptions, TcpListener,
    TcpStream,
};

const COMMAND_CAPACITY: usize = 16;
const CONNECT_TIMEOUT: Duration = Duration::from_secs(5);
const IO_POLL: Duration = Duration::from_millis(10);
const WRITE_TIMEOUT: Duration = Duration::from_secs(2);

#[derive(Clone)]
pub(super) struct WorkerServices {
    pub identity: Arc<Identity>,
    pub credentials: Arc<Credentials>,
    pub admission: AdmissionPool,
    pub events: SyncSender<RuntimeEvent>,
    pub latest_frame: Arc<Mutex<Option<DecodedFrame>>>,
    pub source_sample_pending: Arc<AtomicBool>,
    pub receiver_sample_pending: Arc<AtomicBool>,
    pub epoch: Arc<Instant>,
    pub next_generation: Arc<AtomicU64>,
}

impl WorkerServices {
    fn sample_pending(&self, role: Role) -> &AtomicBool {
        match role {
            Role::Source => &self.source_sample_pending,
            Role::Receiver => &self.receiver_sample_pending,
        }
    }

    /// Sampled counters are cumulative. Leave room for pairing and terminal events
    /// by queueing at most one unobserved sample per role, even if the UI stalls.
    pub(super) fn sample_metrics(
        &self,
        generation: Generation,
        role: Role,
        metrics: &StreamMetrics,
    ) {
        let pending = self.sample_pending(role);
        if pending.swap(true, Ordering::AcqRel) {
            return;
        }
        if self
            .events
            .try_send(RuntimeEvent::Progress {
                generation,
                role,
                metrics: metrics.clone(),
            })
            .is_err()
        {
            pending.store(false, Ordering::Release);
        }
    }

    pub(super) fn sample_taken(&self, role: Role) {
        self.sample_pending(role).store(false, Ordering::Release);
    }

    pub(super) fn allocate_generation(&self) -> Result<Generation, String> {
        const MAX_EXACT: u64 = 9_007_199_254_740_991;
        self.next_generation
            .fetch_update(Ordering::Relaxed, Ordering::Relaxed, |current| {
                (current != 0 && current <= MAX_EXACT).then(|| current + 1)
            })
            .map_err(|_| "application generation space is exhausted".to_owned())
    }
}

#[derive(Debug)]
pub(super) enum WorkerCommand {
    Approve {
        generation: Generation,
        operation: OperationId,
        approved: bool,
    },
    RenderAck {
        generation: Generation,
        decoder_generation: u64,
        frame_id: u32,
        observed_us: u64,
    },
    Stop,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum WorkerKind {
    Source(Generation),
    ReceiverListener,
}

pub(super) struct WorkerControl {
    kind: WorkerKind,
    commands: SyncSender<WorkerCommand>,
    cancel: CancelToken,
    stream: Arc<Mutex<Option<TcpStream>>>,
    active_generation: Arc<AtomicU64>,
    thread: Option<JoinHandle<()>>,
}

impl WorkerControl {
    pub(super) fn source_generation(&self) -> Option<Generation> {
        match self.kind {
            WorkerKind::Source(generation) => Some(generation),
            WorkerKind::ReceiverListener => None,
        }
    }

    pub(super) fn active_generation(&self) -> Generation {
        if self.cancel.is_cancelled() {
            return 0;
        }
        self.active_generation.load(Ordering::Acquire)
    }

    pub(super) fn approve(
        &self,
        generation: Generation,
        operation: OperationId,
        approved: bool,
    ) -> Result<(), String> {
        self.send_for_generation(
            generation,
            WorkerCommand::Approve {
                generation,
                operation,
                approved,
            },
        )
    }

    pub(super) fn acknowledge_render(
        &self,
        generation: Generation,
        decoder_generation: u64,
        frame_id: u32,
        observed_us: u64,
    ) -> Result<(), String> {
        self.send_for_generation(
            generation,
            WorkerCommand::RenderAck {
                generation,
                decoder_generation,
                frame_id,
                observed_us,
            },
        )
    }

    fn send_for_generation(
        &self,
        generation: Generation,
        command: WorkerCommand,
    ) -> Result<(), String> {
        if generation == 0 || self.active_generation() != generation {
            return Err("operation belongs to an inactive application generation".into());
        }
        self.commands
            .try_send(command)
            .map_err(|error| match error {
                TrySendError::Full(_) => "worker command queue is full".to_owned(),
                TrySendError::Disconnected(_) => "application worker has stopped".to_owned(),
            })
    }

    pub(super) fn stop(&self) {
        let _ = self.commands.try_send(WorkerCommand::Stop);
        self.cancel.cancel();
        if let Ok(stream) = self.stream.lock() {
            if let Some(stream) = stream.as_ref() {
                let _ = stream.shutdown();
            }
        }
    }

    pub(super) fn is_finished(&self) -> bool {
        self.thread.as_ref().is_none_or(JoinHandle::is_finished)
    }

    pub(super) fn join(&mut self) {
        if let Some(thread) = self.thread.take() {
            let _ = thread.join();
        }
    }
}

pub(super) fn stream_options() -> StreamOptions {
    StreamOptions {
        nodelay: true,
        blocking: true,
        read_timeout: Some(IO_POLL),
        write_timeout: Some(WRITE_TIMEOUT),
    }
}

/// Worker-side ownership for a dial or the lifetime of a listening socket.
struct WorkerContext {
    services: WorkerServices,
    cancel: CancelToken,
    stream: Arc<Mutex<Option<TcpStream>>>,
    active_generation: Arc<AtomicU64>,
    commands: mpsc::Receiver<WorkerCommand>,
}

fn spawn_worker(
    kind: WorkerKind,
    services: WorkerServices,
    run: impl FnOnce(WorkerContext) + Send + 'static,
) -> Result<WorkerControl, String> {
    let (commands, command_rx) = mpsc::sync_channel(COMMAND_CAPACITY);
    let cancel = CancelToken::new();
    let stream = Arc::new(Mutex::new(None));
    let active_generation = Arc::new(AtomicU64::new(0));
    let context = WorkerContext {
        services,
        cancel: cancel.clone(),
        stream: Arc::clone(&stream),
        active_generation: Arc::clone(&active_generation),
        commands: command_rx,
    };
    let name = match kind {
        WorkerKind::Source(generation) => format!("superconnect-linux-source-{generation}"),
        WorkerKind::ReceiverListener => "superconnect-linux-receiver-listener".to_owned(),
    };
    let thread = thread::Builder::new()
        .name(name)
        .spawn(move || run(context))
        .map_err(|error| format!("could not start Linux worker: {error}"))?;
    Ok(WorkerControl {
        kind,
        commands,
        cancel,
        stream,
        active_generation,
        thread: Some(thread),
    })
}

pub(super) fn spawn_source(
    generation: Generation,
    window: u64,
    target: SocketAddr,
    options: super::types::SourceOptions,
    services: WorkerServices,
) -> Result<WorkerControl, String> {
    spawn_worker(WorkerKind::Source(generation), services, move |worker| {
        session::run_source(worker, generation, window, target, options);
    })
}

pub(super) fn spawn_receiver_listener(
    listener: TcpListener,
    services: WorkerServices,
) -> Result<WorkerControl, String> {
    spawn_worker(WorkerKind::ReceiverListener, services, move |worker| {
        session::run_listener(worker, listener);
    })
}

pub(super) fn listener_options() -> ListenerOptions {
    ListenerOptions {
        address_policy: AddressPolicy::AllowReuse,
        accepted_stream: stream_options(),
        ..ListenerOptions::default()
    }
}

pub(super) fn connect_options() -> ConnectOptions {
    let mut options = ConnectOptions::new(CONNECT_TIMEOUT);
    options.stream = stream_options();
    options
}

pub(super) fn emit_event(
    sender: &SyncSender<RuntimeEvent>,
    mut event: RuntimeEvent,
    cancel: &CancelToken,
) -> bool {
    loop {
        match sender.try_send(event) {
            Ok(()) => return true,
            Err(TrySendError::Disconnected(_)) => return false,
            Err(TrySendError::Full(queued)) => {
                if cancel.is_cancelled() {
                    return false;
                }
                event = queued;
                thread::sleep(Duration::from_millis(1));
            }
        }
    }
}
