mod events;
mod network;
pub(super) use network::{run_listener, run_source};

use std::{
    io,
    sync::{
        mpsc::{Receiver, TryRecvError},
        Arc, Mutex,
    },
    time::{Duration, Instant},
};

use crate::session::{DriverConfig, Role, SessionDriver};
use superconnect_core::session::{SessionGeneration, TimerToken};
use superconnect_transport::{CancelToken, TcpStream, TransportError};

use super::super::{
    media::{DecoderMedia, SourceMedia},
    progress::{observed_us, ReceiverProgress},
    types::{DecodedFrame, Generation, RuntimeEvent, SourceOptions, StreamMetrics},
};
use super::{emit_event, WorkerCommand, WorkerServices};

const READ_BUFFER_BYTES: usize = 64 * 1024;
const TIMER_CAPACITY: usize = 4;
const COMMANDS_PER_TICK: usize = 8;
const METRICS_INTERVAL: Duration = Duration::from_millis(250);
const PING_INTERVAL: Duration = Duration::from_secs(1);
const KEYFRAME_RETRY_INTERVAL_US: u64 = 250_000;

#[derive(Clone, Copy)]
enum TimerKind {
    Handshake(TimerToken),
    Admission(u64),
}

struct Timer {
    deadline: Instant,
    kind: TimerKind,
}

struct SessionLoop<'a> {
    generation: Generation,
    role: Role,
    stream: TcpStream,
    services: WorkerServices,
    cancel: CancelToken,
    commands: &'a Receiver<WorkerCommand>,
    driver: SessionDriver,
    source: Option<SourceMedia>,
    decoder: Option<DecoderMedia>,
    progress: Option<ReceiverProgress>,
    timers: Vec<Timer>,
    metrics: StreamMetrics,
    ready: bool,
    close_transport: bool,
    closed: bool,
    user_stop: bool,
    failure: Option<String>,
    next_capture: Instant,
    capture_interval: Duration,
    next_ping: Instant,
    ping_sequence: u64,
    pending_ping: Option<(u64, u64)>,
    next_metrics: Instant,
    last_keyframe_request_us: Option<u64>,
    keyframe_request_pending: bool,
}

impl<'a> SessionLoop<'a> {
    fn new(
        generation: Generation,
        role: Role,
        stream: TcpStream,
        services: WorkerServices,
        cancel: CancelToken,
        commands: &'a Receiver<WorkerCommand>,
        source_selection: Option<(u64, SourceOptions)>,
    ) -> Result<Self, String> {
        let start_us = observed_us(&services.epoch).max(1);
        let config = DriverConfig::new(generation, role)
            .and_then(|config| config.with_device_name("WSL development"))
            .map_err(|error| format!("invalid Linux session configuration: {error:?}"))?;
        let driver = SessionDriver::new(
            config,
            Arc::clone(&services.identity),
            Arc::clone(&services.credentials),
            Arc::clone(&services.admission),
        )
        .map_err(|error| format!("could not create Linux Core session: {error:?}"))?;
        let source = match source_selection {
            Some((window, options)) => {
                Some(SourceMedia::new(window, options, generation, start_us)?)
            }
            None => None,
        };
        let (decoder, progress) = if role == Role::Receiver {
            (
                Some(
                    DecoderMedia::new()
                        .map_err(|error| format!("could not create H.264 decoder: {error}"))?,
                ),
                Some(ReceiverProgress::new(generation, start_us)?),
            )
        } else {
            (None, None)
        };
        let now = Instant::now();
        let capture_interval = if let Some((_, options)) = source_selection {
            Duration::from_nanos(1_000_000_000_u64 / u64::from(options.fps))
        } else {
            Duration::from_secs(1)
        };
        Ok(Self {
            generation,
            role,
            stream,
            services,
            cancel,
            commands,
            driver,
            source,
            decoder,
            progress,
            timers: Vec::with_capacity(TIMER_CAPACITY),
            metrics: StreamMetrics::default(),
            ready: false,
            close_transport: false,
            closed: false,
            user_stop: false,
            failure: None,
            next_capture: now,
            capture_interval,
            next_ping: now,
            ping_sequence: 1,
            pending_ping: None,
            next_metrics: now + METRICS_INTERVAL,
            last_keyframe_request_us: None,
            keyframe_request_pending: false,
        })
    }

    fn run(&mut self) {
        if self.cancel.is_cancelled() {
            self.user_stop = true;
            let _ = self.stream.shutdown();
            self.emit_termination();
            return;
        }
        let output = self
            .driver
            .start(|bytes| write_all(&self.stream, &mut self.metrics, bytes));
        self.consume(output);
        let mut bytes = [0_u8; READ_BUFFER_BYTES];
        while !self.closed {
            if self.cancel.is_cancelled() {
                self.user_stop = true;
                break;
            }
            self.process_commands();
            if self.user_stop || self.closed || self.failure.is_some() {
                break;
            }
            self.fire_timers();
            if self.close_transport || self.closed {
                break;
            }
            self.tick_media();
            self.send_receiver_progress();
            self.send_metrics_if_due();
            if self.close_transport || self.closed || self.failure.is_some() {
                break;
            }

            match self.stream.read(&mut bytes) {
                Ok(0) if self.cancel.is_cancelled() => {
                    self.user_stop = true;
                    break;
                }
                Ok(0) => {
                    self.failure
                        .get_or_insert_with(|| "peer closed the TCP stream".into());
                    self.report_transport_failure();
                    break;
                }
                Ok(length) => self.receive_bytes(&bytes[..length]),
                Err(TransportError::Io(error))
                    if matches!(
                        error.kind(),
                        io::ErrorKind::WouldBlock | io::ErrorKind::TimedOut
                    ) => {}
                Err(TransportError::Cancelled | TransportError::Closed)
                    if self.cancel.is_cancelled() =>
                {
                    self.user_stop = true;
                    break;
                }
                Err(error) => {
                    self.failure.get_or_insert_with(|| error.to_string());
                    self.report_transport_failure();
                    break;
                }
            }
        }

        if self.user_stop && !self.cancel.is_cancelled() && !self.driver.is_closed() {
            let output = self
                .driver
                .graceful_close(|bytes| write_all(&self.stream, &mut self.metrics, bytes));
            self.consume(output);
        }
        if self.close_transport
            || self.user_stop
            || self.failure.is_some()
            || self.driver.is_closed()
        {
            let _ = self.stream.shutdown();
            let output = self
                .driver
                .transport_closed(|bytes| write_all(&self.stream, &mut self.metrics, bytes));
            self.consume(output);
            self.closed = true;
        }
        self.emit_termination();
    }

    fn process_commands(&mut self) {
        for _ in 0..COMMANDS_PER_TICK {
            match self.commands.try_recv() {
                Ok(WorkerCommand::Approve {
                    generation,
                    operation,
                    approved,
                }) if generation == self.generation => {
                    let output = self.driver.approve_pairing(
                        SessionGeneration::new(generation),
                        operation,
                        approved,
                        |bytes| write_all(&self.stream, &mut self.metrics, bytes),
                    );
                    self.consume(output);
                }
                Ok(WorkerCommand::RenderAck {
                    generation,
                    decoder_generation,
                    frame_id,
                    observed_us: render_us,
                }) if generation == self.generation => {
                    if let Some(progress) = self.progress.as_mut() {
                        if decoder_generation == progress.decoder_generation()
                            && progress.render_ack(frame_id, render_us)
                        {
                            self.metrics.render_calls = self.metrics.render_calls.saturating_add(1);
                        }
                    }
                }
                Ok(WorkerCommand::Stop) => {
                    self.user_stop = true;
                    break;
                }
                Ok(_) => {}
                Err(TryRecvError::Empty | TryRecvError::Disconnected) => break,
            }
        }
    }

    fn fire_timers(&mut self) {
        let now = Instant::now();
        let mut due = Vec::new();
        self.timers.retain(|timer| {
            if timer.deadline <= now {
                due.push(timer.kind);
                false
            } else {
                true
            }
        });
        for timer in due {
            let output = match timer {
                TimerKind::Handshake(token) => self.driver.handshake_timeout(
                    SessionGeneration::new(self.generation),
                    token,
                    |bytes| write_all(&self.stream, &mut self.metrics, bytes),
                ),
                TimerKind::Admission(token) => self.driver.admission_timeout(token, |bytes| {
                    write_all(&self.stream, &mut self.metrics, bytes)
                }),
            };
            self.consume(output);
        }
    }

    fn receive_bytes(&mut self, mut bytes: &[u8]) {
        loop {
            let output = self.driver.receive(bytes, |frame| {
                write_all(&self.stream, &mut self.metrics, frame)
            });
            let processed = output.inbound_frame_processed;
            self.consume(output);
            // Drain commands between Core frames, including when one read contained many AUs.
            self.process_commands();
            if !processed
                || self.closed
                || self.close_transport
                || self.user_stop
                || self.cancel.is_cancelled()
                || self.failure.is_some()
            {
                break;
            }
            bytes = &[];
        }
    }

    fn report_transport_failure(&mut self) {
        let output = self
            .driver
            .transport_failed(|bytes| write_all(&self.stream, &mut self.metrics, bytes));
        self.consume(output);
        self.close_transport = true;
    }

    fn emit(&mut self, event: RuntimeEvent) {
        if !emit_event(&self.services.events, event, &self.cancel) && !self.cancel.is_cancelled() {
            self.failure
                .get_or_insert_with(|| "Linux UI event queue is unavailable".into());
            self.close_transport = true;
        }
    }

    fn emit_termination(&mut self) {
        let event = match self.failure.take() {
            Some(reason) => RuntimeEvent::Failed {
                generation: self.generation,
                role: self.role,
                reason,
            },
            None => RuntimeEvent::Stopped {
                generation: self.generation,
                role: self.role,
            },
        };
        let _ = emit_event(&self.services.events, event, &self.cancel);
    }
}

fn write_all(stream: &TcpStream, metrics: &mut StreamMetrics, bytes: &[u8]) -> io::Result<()> {
    match stream.write_all_report(bytes) {
        Ok(progress) => {
            metrics.bytes_written = metrics
                .bytes_written
                .saturating_add(progress.bytes_written as u64);
            metrics.last_write_us = elapsed_us(progress.elapsed);
            Ok(())
        }
        Err(failure) => {
            metrics.bytes_written = metrics
                .bytes_written
                .saturating_add(failure.bytes_written as u64);
            metrics.last_write_us = elapsed_us(failure.elapsed);
            Err(failure.error)
        }
    }
}

fn publish_stream(slot: &Mutex<Option<TcpStream>>, stream: &TcpStream) {
    if let Ok(mut active) = slot.lock() {
        *active = Some(stream.clone_owned());
    }
}

fn clear_stream(slot: &Mutex<Option<TcpStream>>) {
    if let Ok(mut active) = slot.lock() {
        *active = None;
    }
}

fn elapsed_us(duration: Duration) -> u64 {
    u64::try_from(duration.as_micros()).unwrap_or(u64::MAX)
}
