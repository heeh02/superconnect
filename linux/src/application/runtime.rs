use std::{
    net::{IpAddr, Ipv4Addr, SocketAddr},
    sync::{
        atomic::AtomicU64,
        mpsc::{self, Receiver},
        Arc, Mutex,
    },
    time::Instant,
};

use crate::{
    credentials::{Credentials, Identity},
    session::{AdmissionPool, Role},
};
use superconnect_transport::TcpListener;

use super::{
    progress::observed_us,
    types::{DecodedFrame, Generation, RuntimeError, RuntimeEvent, SourceOptions, WindowId},
    worker::{
        listener_options, spawn_receiver_listener, spawn_source, WorkerControl, WorkerServices,
    },
};

const EVENT_CAPACITY: usize = 128;

/// UI-owned coordinator. All socket, capture, codec, and session work runs on owned workers.
pub struct ApplicationRuntime {
    services: WorkerServices,
    event_rx: Receiver<RuntimeEvent>,
    pending_source_terminal: Option<(Generation, RuntimeEvent)>,
    source: Option<WorkerControl>,
    receiver: Option<WorkerControl>,
    shutdown: bool,
}

impl ApplicationRuntime {
    pub fn new(
        identity: Arc<Identity>,
        credentials: Arc<Credentials>,
        admission: AdmissionPool,
    ) -> Self {
        let (events, event_rx) = mpsc::sync_channel(EVENT_CAPACITY);
        let services = WorkerServices {
            identity,
            credentials,
            admission,
            events,
            latest_frame: Arc::new(Mutex::new(None)),
            source_sample_pending: Arc::default(),
            receiver_sample_pending: Arc::default(),
            epoch: Arc::new(Instant::now()),
            next_generation: Arc::new(AtomicU64::new(1)),
        };
        Self {
            services,
            event_rx,
            pending_source_terminal: None,
            source: None,
            receiver: None,
            shutdown: false,
        }
    }

    /// Microseconds since this runtime was created, shared with its workers and the UI.
    pub fn observed_us(&self) -> u64 {
        observed_us(&self.services.epoch)
    }

    pub fn start_loopback_listener(&mut self, port: u16) -> Result<SocketAddr, RuntimeError> {
        self.ensure_running()?;
        self.reap();
        if self.receiver.is_some() {
            return Err("Linux receiver listener is already active or stopping".into());
        }
        let address = SocketAddr::new(IpAddr::V4(Ipv4Addr::LOCALHOST), port);
        let listener = TcpListener::bind(address, listener_options())
            .map_err(|error| format!("could not bind Linux receiver on {address}: {error}"))?;
        let bound = listener
            .local_addr()
            .map_err(|error| format!("could not read Linux receiver address: {error}"))?;
        let worker = spawn_receiver_listener(listener, self.services.clone())?;
        self.receiver = Some(worker);
        let _ = self
            .services
            .events
            .try_send(RuntimeEvent::ListenerReady { address: bound });
        Ok(bound)
    }

    pub fn start_source(
        &mut self,
        window: WindowId,
        target: SocketAddr,
        options: SourceOptions,
    ) -> Result<Generation, RuntimeError> {
        self.ensure_running()?;
        self.reap();
        if self.source.is_some() {
            return Err("Linux share is already active or stopping".into());
        }
        if window == 0 {
            return Err("select an X11 window before starting a share".into());
        }
        if !target.ip().is_loopback() || target.port() == 0 {
            return Err(
                "Linux development casting connects only to a loopback IP and nonzero port".into(),
            );
        }
        if !(1..=120).contains(&options.fps)
            || !(64_000..=50_000_000).contains(&options.bitrate_bps)
        {
            return Err("share rate must be 1–120 fps and bitrate 64 kbps–50 Mbps".into());
        }
        let generation = self.services.allocate_generation()?;
        let worker = spawn_source(generation, window, target, options, self.services.clone())?;
        self.source = Some(worker);
        Ok(generation)
    }

    pub fn approve_pairing(
        &self,
        generation: Generation,
        operation: u64,
        approved: bool,
    ) -> Result<(), RuntimeError> {
        for worker in [&self.source, &self.receiver].into_iter().flatten() {
            if worker.active_generation() == generation {
                return worker.approve(generation, operation, approved);
            }
        }
        Err("pairing request belongs to an inactive application generation".into())
    }

    pub fn stop_source(&mut self, generation: Option<Generation>) {
        if let Some(worker) = self.source.as_ref() {
            if generation.is_none() || generation == worker.source_generation() {
                worker.stop();
            }
        }
        self.reap();
    }

    pub fn stop_receivers(&mut self) {
        if let Some(worker) = self.receiver.as_ref() {
            worker.stop();
        }
        self.reap();
    }

    pub fn stop_all(&mut self) {
        if let Some(worker) = self.source.as_ref() {
            worker.stop();
        }
        if let Some(worker) = self.receiver.as_ref() {
            worker.stop();
        }
        self.reap();
    }

    pub fn poll_event(&mut self) -> Option<RuntimeEvent> {
        self.reap();
        let source_generation = self
            .source
            .as_ref()
            .and_then(WorkerControl::source_generation);
        self.next_event(source_generation)
    }

    fn next_event(&mut self, source_generation: Option<Generation>) -> Option<RuntimeEvent> {
        // The source reports its terminal result before dropping X11 and codec handles.
        // Publish it only after reap has retired that worker, so the UI can restart
        // immediately. Keep draining unrelated receiver events while teardown runs.
        if self
            .pending_source_terminal
            .as_ref()
            .is_some_and(|(generation, _)| source_generation != Some(*generation))
        {
            return self.pending_source_terminal.take().map(|(_, event)| event);
        }
        loop {
            let event = self.event_rx.try_recv().ok()?;
            match event {
                RuntimeEvent::Stopped {
                    generation,
                    role: Role::Source,
                }
                | RuntimeEvent::Failed {
                    generation,
                    role: Role::Source,
                    ..
                } if source_generation == Some(generation) => {
                    self.pending_source_terminal = Some((generation, event));
                }
                RuntimeEvent::Progress { role, .. } => {
                    self.services.sample_taken(role);
                    return Some(event);
                }
                _ => return Some(event),
            }
        }
    }

    /// Take the newest decoded output once. The worker never waits for the UI to
    /// present a frame. An older session's output cannot enter a new receiver.
    pub fn poll_decoded_frame(&mut self) -> Option<DecodedFrame> {
        self.reap();
        let frame = self.services.latest_frame.lock().ok()?.take()?;
        let active = self.receiver.as_ref()?.active_generation();
        (active == frame.generation).then_some(frame)
    }

    /// Call only after the UI's native paint call succeeds for this decoded frame.
    pub fn acknowledge_render(
        &self,
        generation: Generation,
        decoder_generation: u64,
        frame_id: u32,
        observed_us: u64,
    ) -> Result<(), RuntimeError> {
        let Some(worker) = self.receiver.as_ref() else {
            return Err("Linux receiver is no longer active".into());
        };
        if worker.active_generation() != generation {
            return Err("render acknowledgement belongs to an inactive generation".into());
        }
        worker.acknowledge_render(generation, decoder_generation, frame_id, observed_us)
    }

    /// Join only workers that have already finished; call from the UI loop to retire handles.
    pub fn reap(&mut self) {
        reap_worker(&mut self.source);
        reap_worker(&mut self.receiver);
    }

    /// Cancels sockets and joins every worker. Use during application shutdown.
    pub fn shutdown(&mut self) {
        if self.shutdown {
            return;
        }
        self.stop_all();
        if let Some(worker) = self.source.as_mut() {
            worker.join();
        }
        if let Some(worker) = self.receiver.as_mut() {
            worker.join();
        }
        self.source = None;
        self.receiver = None;
        self.shutdown = true;
    }

    fn ensure_running(&self) -> Result<(), RuntimeError> {
        if self.shutdown {
            Err("Linux application runtime has shut down".into())
        } else {
            Ok(())
        }
    }
}

impl Drop for ApplicationRuntime {
    fn drop(&mut self) {
        self.shutdown();
    }
}

fn reap_worker(worker: &mut Option<WorkerControl>) {
    if worker.as_ref().is_some_and(WorkerControl::is_finished) {
        if let Some(mut finished) = worker.take() {
            finished.join();
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use superconnect_core::admission::ScAdmission;

    fn runtime() -> ApplicationRuntime {
        ApplicationRuntime::new(
            Arc::new(Identity::generate().unwrap()),
            Arc::new(Credentials::default()),
            Arc::new(Mutex::new(ScAdmission::new(4).unwrap())),
        )
    }

    #[test]
    fn stalled_metrics_cannot_fill_the_event_queue_or_hide_terminal_events() {
        let mut runtime = runtime();
        for _ in 0..EVENT_CAPACITY * 2 {
            runtime
                .services
                .sample_metrics(7, Role::Source, &Default::default());
            runtime
                .services
                .sample_metrics(9, Role::Receiver, &Default::default());
        }
        runtime
            .services
            .events
            .try_send(RuntimeEvent::Stopped {
                generation: 7,
                role: Role::Source,
            })
            .unwrap();
        for role in [Role::Source, Role::Receiver] {
            assert!(
                matches!(runtime.poll_event(), Some(RuntimeEvent::Progress { role: actual, .. }) if actual == role)
            );
        }
        assert!(matches!(
            runtime.poll_event(),
            Some(RuntimeEvent::Stopped { generation: 7, .. })
        ));
        assert!(runtime.poll_event().is_none());
        runtime
            .services
            .sample_metrics(9, Role::Receiver, &Default::default());
        assert!(matches!(
            runtime.poll_event(),
            Some(RuntimeEvent::Progress { generation: 9, .. })
        ));
    }

    #[test]
    fn source_terminal_waits_for_retirement_without_holding_receiver_events() {
        let mut runtime = runtime();
        for terminal in [
            RuntimeEvent::Stopped {
                generation: 7,
                role: Role::Source,
            },
            RuntimeEvent::Failed {
                generation: 7,
                role: Role::Source,
                reason: "closed".into(),
            },
        ] {
            runtime.services.events.try_send(terminal).unwrap();
            runtime
                .services
                .events
                .try_send(RuntimeEvent::Stopped {
                    generation: 9,
                    role: Role::Receiver,
                })
                .unwrap();
            assert!(matches!(
                runtime.next_event(Some(7)),
                Some(RuntimeEvent::Stopped {
                    generation: 9,
                    role: Role::Receiver
                })
            ));
            assert!(runtime.next_event(Some(7)).is_none());
            assert!(matches!(
                runtime.next_event(None),
                Some(RuntimeEvent::Stopped {
                    generation: 7,
                    role: Role::Source
                }) | Some(RuntimeEvent::Failed {
                    generation: 7,
                    role: Role::Source,
                    ..
                })
            ));
            assert!(runtime.next_event(None).is_none());
        }
    }
}
