use super::super::super::types::{Generation, RuntimeEvent, SourceOptions};
use super::super::{connect_options, emit_event, WorkerContext};
use super::{clear_stream, publish_stream, SessionLoop};
use crate::session::Role;
use std::{net::SocketAddr, sync::atomic::Ordering, thread, time::Duration};
use superconnect_transport::{TcpListener, TcpStream, TransportError};

impl WorkerContext {
    fn run_connected(
        &self,
        generation: Generation,
        stream: TcpStream,
        selection: Option<(u64, SourceOptions)>,
    ) {
        let role = if selection.is_some() {
            Role::Source
        } else {
            Role::Receiver
        };
        publish_stream(&self.stream, &stream);
        self.active_generation.store(generation, Ordering::Release);
        let session = SessionLoop::new(
            generation,
            role,
            stream,
            self.services.clone(),
            self.cancel.clone(),
            &self.commands,
            selection,
        );
        match session {
            Ok(mut session) => session.run(),
            Err(reason) => {
                emit_event(
                    &self.services.events,
                    RuntimeEvent::Failed {
                        generation,
                        role,
                        reason,
                    },
                    &self.cancel,
                );
            }
        }
        self.active_generation.store(0, Ordering::Release);
        clear_stream(&self.stream);
        if role == Role::Receiver {
            // This listener serves one generation at a time. Release its last frame
            // before accepting another peer, even when the UI stopped polling.
            let pending = self
                .services
                .latest_frame
                .lock()
                .ok()
                .and_then(|mut slot| slot.take());
            drop(pending);
        }
    }
}

pub(in crate::application::worker) fn run_source(
    worker: WorkerContext,
    generation: Generation,
    window: u64,
    target: SocketAddr,
    options: SourceOptions,
) {
    match TcpStream::connect_numeric(target, connect_options(), &worker.cancel) {
        Ok(stream) => worker.run_connected(generation, stream, Some((window, options))),
        Err(error) => {
            let event = if worker.cancel.is_cancelled() {
                RuntimeEvent::Stopped {
                    generation,
                    role: Role::Source,
                }
            } else {
                RuntimeEvent::Failed {
                    generation,
                    role: Role::Source,
                    reason: error.to_string(),
                }
            };
            emit_event(&worker.services.events, event, &worker.cancel);
        }
    }
}

pub(in crate::application::worker) fn run_listener(worker: WorkerContext, listener: TcpListener) {
    let cancel = &worker.cancel;
    let services = &worker.services;
    while !cancel.is_cancelled() {
        let (stream, _) = match listener.accept(cancel) {
            Ok(value) => value,
            Err(TransportError::Cancelled) => break,
            Err(error) => {
                let Ok(generation) = services.allocate_generation() else {
                    break;
                };
                let _ = emit_event(
                    &services.events,
                    RuntimeEvent::Failed {
                        generation,
                        role: Role::Receiver,
                        reason: error.to_string(),
                    },
                    cancel,
                );
                if !cancel.is_cancelled() {
                    thread::sleep(Duration::from_millis(25));
                }
                continue;
            }
        };
        let generation = match services.allocate_generation() {
            Ok(generation) => generation,
            Err(_) => {
                let _ = stream.shutdown();
                break;
            }
        };
        worker.run_connected(generation, stream, None);
    }
}
