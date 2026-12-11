use std::{
    net::{IpAddr, Ipv4Addr, SocketAddr},
    sync::{
        atomic::AtomicU64,
        mpsc::{self, Receiver, TryRecvError},
        Arc,
    },
    time::Instant,
};

use crate::{
    credentials::{Credentials, Identity},
    session::AdmissionPool,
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
const DECODED_FRAME_CAPACITY: usize = 1;

/// UI-owned coordinator. All socket, capture, codec, and session work runs on owned workers.
pub struct ApplicationRuntime {
    services: WorkerServices,
    event_rx: Receiver<RuntimeEvent>,
    frame_rx: Receiver<DecodedFrame>,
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
        let (frames, frame_rx) = mpsc::sync_channel(DECODED_FRAME_CAPACITY);
        let services = WorkerServices {
            identity,
            credentials,
            admission,
            events,
            frames,
            epoch: Arc::new(Instant::now()),
            next_generation: Arc::new(AtomicU64::new(1)),
        };
        Self {
            services,
            event_rx,
            frame_rx,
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
        self.event_rx.try_recv().ok()
    }

    pub fn poll_decoded_frame(&mut self) -> Option<DecodedFrame> {
        self.reap();
        loop {
            match self.frame_rx.try_recv() {
                Ok(frame)
                    if self
                        .receiver
                        .as_ref()
                        .is_some_and(|worker| worker.active_generation() == frame.generation) =>
                {
                    return Some(frame);
                }
                Ok(_) => continue,
                Err(TryRecvError::Empty | TryRecvError::Disconnected) => return None,
            }
        }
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
