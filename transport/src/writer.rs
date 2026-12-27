use crate::socket::{lock, TcpStream};
use std::{
    collections::{HashSet, VecDeque},
    io,
    sync::{Arc, Condvar, Mutex, MutexGuard},
    thread::{self, JoinHandle},
    time::{Duration, Instant},
};
use zeroize::Zeroize;

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum CompletionStatus {
    Written,
    Failed,
    Cancelled,
}

#[derive(Clone, Debug, Eq, PartialEq)]
pub struct Completion {
    pub token: u64,
    pub status: CompletionStatus,
    pub bytes_accepted: usize,
    pub bytes_written: usize,
    pub queue_wait_ns: u64,
    pub write_ns: u64,
    /// Native OS error code when available; zero when unavailable or not applicable.
    pub os_error: i32,
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub struct QueueLimits {
    pub max_items: usize,
    pub max_bytes: usize,
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub struct QueueSnapshot {
    pub queued_items: usize,
    pub queued_bytes: usize,
    pub in_flight_items: usize,
    pub in_flight_bytes: usize,
    pub completion_items: usize,
    pub outstanding_items: usize,
    pub outstanding_bytes: usize,
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum SubmitError {
    Closed,
    QueueFull,
    TooLarge,
    DuplicateToken,
}

impl std::fmt::Display for SubmitError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str(match self {
            Self::Closed => "writer is closed",
            Self::QueueFull => "writer item or byte bound is full",
            Self::TooLarge => "payload exceeds the writer byte bound",
            Self::DuplicateToken => "operation token is already outstanding",
        })
    }
}

impl std::error::Error for SubmitError {}

struct Pending {
    token: u64,
    bytes: Vec<u8>,
    queued_at: Instant,
}

#[derive(Clone, Copy)]
enum StopReason {
    Cancelled,
    Failed(i32),
}

struct State {
    queue: VecDeque<Pending>,
    completions: VecDeque<Completion>,
    tokens: HashSet<u64>,
    queued_bytes: usize,
    in_flight_bytes: usize,
    in_flight: bool,
    outstanding_bytes: usize,
    stop_reason: Option<StopReason>,
    worker_done: bool,
}

struct Shared {
    limits: QueueLimits,
    state: Mutex<State>,
    work_ready: Condvar,
    completion_ready: Condvar,
}

/// Holds admission through the caller's copy and enqueue. Dropping an unfilled slot
/// (for example on allocation failure) releases the lock without charging any credits.
pub(crate) struct Submission<'a> {
    state: MutexGuard<'a, State>,
    work_ready: &'a Condvar,
    token: u64,
    length: usize,
}

impl Submission<'_> {
    pub(crate) fn enqueue(mut self, bytes: Vec<u8>) {
        assert_eq!(bytes.len(), self.length);
        self.state.outstanding_bytes += self.length;
        self.state.tokens.insert(self.token);
        self.state.queued_bytes += self.length;
        self.state.queue.push_back(Pending {
            token: self.token,
            bytes,
            queued_at: Instant::now(),
        });
        self.work_ready.notify_one();
    }
}

/// A single FIFO writer with bounded accepted item count, aggregate payload bytes, and
/// completion records. Credits remain in use until the caller polls the matching completion.
pub struct BoundedWriter {
    stream: TcpStream,
    shared: Arc<Shared>,
    worker: Mutex<Option<JoinHandle<()>>>,
}

impl BoundedWriter {
    pub fn new(stream: TcpStream, limits: QueueLimits) -> io::Result<Self> {
        if limits.max_items == 0 || limits.max_bytes == 0 {
            return Err(io::Error::new(
                io::ErrorKind::InvalidInput,
                "writer bounds must be nonzero",
            ));
        }
        let shared = Arc::new(Shared {
            limits,
            state: Mutex::new(State {
                queue: VecDeque::new(),
                completions: VecDeque::new(),
                tokens: HashSet::new(),
                queued_bytes: 0,
                in_flight_bytes: 0,
                in_flight: false,
                outstanding_bytes: 0,
                stop_reason: None,
                worker_done: false,
            }),
            work_ready: Condvar::new(),
            completion_ready: Condvar::new(),
        });
        let worker_stream = stream.clone_owned();
        let worker_shared = Arc::clone(&shared);
        let worker = thread::Builder::new()
            .name("superconnect-tcp-writer".to_owned())
            .spawn(move || run_writer(worker_stream, worker_shared))?;
        Ok(Self {
            stream,
            shared,
            worker: Mutex::new(Some(worker)),
        })
    }

    /// Transfers ownership on success. A rejected payload is returned unchanged to the caller.
    pub fn try_submit(&self, token: u64, bytes: Vec<u8>) -> Result<(), (SubmitError, Vec<u8>)> {
        let slot = match self.admit(token, bytes.len()) {
            Ok(slot) => slot,
            Err(error) => return Err((error, bytes)),
        };
        slot.enqueue(bytes);
        Ok(())
    }

    pub(crate) fn admit(&self, token: u64, length: usize) -> Result<Submission<'_>, SubmitError> {
        let state = lock(&self.shared.state);
        if state.stop_reason.is_some() {
            return Err(SubmitError::Closed);
        }
        if length > self.shared.limits.max_bytes {
            return Err(SubmitError::TooLarge);
        }
        if state.tokens.contains(&token) {
            return Err(SubmitError::DuplicateToken);
        }
        if state.tokens.len() >= self.shared.limits.max_items
            || state.outstanding_bytes > self.shared.limits.max_bytes - length
        {
            return Err(SubmitError::QueueFull);
        }
        Ok(Submission {
            state,
            work_ready: &self.shared.work_ready,
            token,
            length,
        })
    }

    /// Polls one completion. A zero timeout is nonblocking; None waits until completion or close.
    pub fn poll_completion(&self, timeout: Option<Duration>) -> Option<Completion> {
        let started = Instant::now();
        let mut state = lock(&self.shared.state);
        loop {
            if let Some(completion) = state.completions.pop_front() {
                state.tokens.remove(&completion.token);
                state.outstanding_bytes = state
                    .outstanding_bytes
                    .saturating_sub(completion.bytes_accepted);
                return Some(completion);
            }
            if state.worker_done {
                return None;
            }
            match timeout {
                Some(limit) if limit.is_zero() => return None,
                Some(limit) => {
                    let remaining = limit.saturating_sub(started.elapsed());
                    if remaining.is_zero() {
                        return None;
                    }
                    let result = self.shared.completion_ready.wait_timeout(state, remaining);
                    let (next, elapsed) = result.unwrap_or_else(std::sync::PoisonError::into_inner);
                    state = next;
                    if elapsed.timed_out() && state.completions.is_empty() {
                        return None;
                    }
                }
                None => {
                    state = self
                        .shared
                        .completion_ready
                        .wait(state)
                        .unwrap_or_else(std::sync::PoisonError::into_inner);
                }
            }
        }
    }

    pub fn snapshot(&self) -> QueueSnapshot {
        let state = lock(&self.shared.state);
        QueueSnapshot {
            queued_items: state.queue.len(),
            queued_bytes: state.queued_bytes,
            in_flight_items: usize::from(state.in_flight),
            in_flight_bytes: state.in_flight_bytes,
            completion_items: state.completions.len(),
            outstanding_items: state.tokens.len(),
            outstanding_bytes: state.outstanding_bytes,
        }
    }

    /// Permanently closes submission, cancels queued work, and shuts down the shared connection
    /// so a blocked in-flight write is woken. Completion records remain available to poll.
    pub fn shutdown(&self) {
        {
            let mut state = lock(&self.shared.state);
            if state.stop_reason.is_none() {
                state.stop_reason = Some(StopReason::Cancelled);
            }
            self.shared.work_ready.notify_all();
        }
        let _ = self.stream.shutdown();
    }

    pub fn is_closed(&self) -> bool {
        lock(&self.shared.state).stop_reason.is_some()
    }

    fn join_worker(&self) {
        if let Some(worker) = lock(&self.worker).take() {
            let _ = worker.join();
        }
    }
}

impl Drop for BoundedWriter {
    fn drop(&mut self) {
        self.shutdown();
        self.join_worker();
    }
}

fn run_writer(stream: TcpStream, shared: Arc<Shared>) {
    loop {
        let pending = {
            let mut state = lock(&shared.state);
            loop {
                if let Some(reason) = state.stop_reason {
                    while let Some(mut pending) = state.queue.pop_front() {
                        state.queued_bytes = state.queued_bytes.saturating_sub(pending.bytes.len());
                        let accepted = pending.bytes.len();
                        pending.bytes.zeroize();
                        state.completions.push_back(Completion {
                            token: pending.token,
                            status: match reason {
                                StopReason::Cancelled => CompletionStatus::Cancelled,
                                StopReason::Failed(_) => CompletionStatus::Failed,
                            },
                            bytes_accepted: accepted,
                            bytes_written: 0,
                            queue_wait_ns: elapsed_ns(pending.queued_at.elapsed()),
                            write_ns: 0,
                            os_error: match reason {
                                StopReason::Failed(code) => code,
                                StopReason::Cancelled => 0,
                            },
                        });
                    }
                    state.worker_done = true;
                    shared.completion_ready.notify_all();
                    return;
                }
                if let Some(pending) = state.queue.pop_front() {
                    let length = pending.bytes.len();
                    state.queued_bytes = state.queued_bytes.saturating_sub(length);
                    state.in_flight_bytes = length;
                    state.in_flight = true;
                    break pending;
                }
                state = shared
                    .work_ready
                    .wait(state)
                    .unwrap_or_else(std::sync::PoisonError::into_inner);
            }
        };

        let accepted = pending.bytes.len();
        let queue_wait_ns = elapsed_ns(pending.queued_at.elapsed());
        let result = stream.write_all_report(&pending.bytes);
        let (status, bytes_written, write_ns, error_code) = match result {
            Ok(progress) => (
                CompletionStatus::Written,
                progress.bytes_written,
                elapsed_ns(progress.elapsed),
                0,
            ),
            Err(failure) => (
                CompletionStatus::Failed,
                failure.bytes_written,
                elapsed_ns(failure.elapsed),
                failure.error.raw_os_error().unwrap_or(0),
            ),
        };
        let mut pending = pending;
        pending.bytes.zeroize();

        let mut shutdown_stream = false;
        {
            let mut state = lock(&shared.state);
            state.in_flight_bytes = 0;
            state.in_flight = false;
            let final_status = match state.stop_reason {
                Some(StopReason::Cancelled) if status == CompletionStatus::Failed => {
                    CompletionStatus::Cancelled
                }
                Some(StopReason::Failed(_)) => CompletionStatus::Failed,
                _ => status,
            };
            state.completions.push_back(Completion {
                token: pending.token,
                status: final_status,
                bytes_accepted: accepted,
                bytes_written,
                queue_wait_ns,
                write_ns,
                os_error: if final_status == CompletionStatus::Failed {
                    error_code
                } else {
                    0
                },
            });
            if status == CompletionStatus::Failed && state.stop_reason.is_none() {
                state.stop_reason = Some(StopReason::Failed(error_code));
                shutdown_stream = true;
            }
            shared.completion_ready.notify_all();
        }
        if shutdown_stream {
            let _ = stream.shutdown();
        }
    }
}

fn elapsed_ns(duration: Duration) -> u64 {
    duration.as_nanos().min(u64::MAX as u128) as u64
}

#[cfg(test)]
#[path = "writer_tests.rs"]
mod tests;
