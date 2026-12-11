use super::{
    connect_is_ready, is_connect_pending, lock, wait_for_connect, CancelToken, ConnectOptions,
    StreamOptions, TransportError, TransportResult, MAX_CANCEL_POLL_INTERVAL,
};
#[cfg(windows)]
use super::{wait_for_event, READ, WRITE};
#[cfg(test)]
use socket2::SockRef;
use socket2::{Domain, Protocol, SockAddr, Socket, Type};
#[cfg(test)]
use std::sync::MutexGuard;
use std::{
    io::{self, Read, Write},
    net::{Shutdown, SocketAddr, TcpStream as StdTcpStream},
    sync::{
        atomic::{AtomicBool, Ordering},
        Arc, Mutex,
    },
    time::{Duration, Instant},
};

#[cfg(windows)]
const WINDOWS_IO_POLL_INTERVAL: Duration = Duration::from_millis(25);

struct StreamInner {
    stream: StdTcpStream,
    read_gate: Mutex<()>,
    write_gate: Mutex<()>,
    blocking: AtomicBool,
    closed: AtomicBool,
}

/// An owned shared handle to one TCP byte stream.
///
/// Cloning this value shares the same socket and serializes read calls with one another and
/// write calls with one another. A shutdown on any clone affects the shared connection.
#[derive(Clone)]
pub struct TcpStream(Arc<StreamInner>);

#[derive(Clone, Copy, Debug, Default)]
pub struct WriteProgress {
    pub bytes_written: usize,
    pub elapsed: Duration,
}

#[derive(Debug)]
pub struct WriteFailure {
    pub error: io::Error,
    pub bytes_written: usize,
    pub elapsed: Duration,
}

impl std::fmt::Display for WriteFailure {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(
            f,
            "TCP write failed after {} locally written bytes: {}",
            self.bytes_written, self.error
        )
    }
}

impl std::error::Error for WriteFailure {
    fn source(&self) -> Option<&(dyn std::error::Error + 'static)> {
        Some(&self.error)
    }
}

impl TcpStream {
    pub fn connect_numeric(
        address: SocketAddr,
        options: ConnectOptions,
        cancel: &CancelToken,
    ) -> TransportResult<Self> {
        if options.cancellation_poll_interval.is_zero()
            || options.cancellation_poll_interval > MAX_CANCEL_POLL_INTERVAL
        {
            return Err(io::Error::new(
                io::ErrorKind::InvalidInput,
                "connect poll interval must be 1-100 ms",
            )
            .into());
        }
        if options.timeout.is_zero() {
            return Err(io::Error::new(io::ErrorKind::TimedOut, "connect deadline elapsed").into());
        }
        cancel.check()?;
        let socket = Socket::new(
            Domain::for_address(address),
            Type::STREAM,
            Some(Protocol::TCP),
        )?;
        socket.set_nonblocking(true)?;
        match socket.connect(&SockAddr::from(address)) {
            Ok(()) => {}
            Err(error) if is_connect_pending(&error) => {
                wait_for_connect(options, cancel, |timeout| {
                    connect_is_ready(&socket, timeout)
                })?;
            }
            Err(error) => return Err(error.into()),
        }
        cancel.check()?;
        let stream: StdTcpStream = socket.into();
        Self::from_std(stream, options.stream).map_err(Into::into)
    }

    pub(super) fn from_std(stream: StdTcpStream, options: StreamOptions) -> io::Result<Self> {
        // Windows shutdown does not reliably interrupt an already-blocked synchronous recv or
        // send. Keep the OS socket nonblocking there and preserve the public blocking behavior
        // with readiness waits that can observe the shared closed flag.
        #[cfg(windows)]
        stream.set_nonblocking(true)?;
        #[cfg(not(windows))]
        stream.set_nonblocking(!options.blocking)?;
        stream.set_nodelay(options.nodelay)?;
        stream.set_read_timeout(options.read_timeout)?;
        stream.set_write_timeout(options.write_timeout)?;
        Ok(Self(Arc::new(StreamInner {
            stream,
            read_gate: Mutex::new(()),
            write_gate: Mutex::new(()),
            blocking: AtomicBool::new(options.blocking),
            closed: AtomicBool::new(false),
        })))
    }

    pub fn clone_owned(&self) -> Self {
        self.clone()
    }

    pub fn read(&self, buffer: &mut [u8]) -> TransportResult<usize> {
        let _guard = lock(&self.0.read_gate);
        self.read_locked(buffer)
    }

    pub fn read_exact(&self, buffer: &mut [u8]) -> TransportResult<()> {
        let _guard = lock(&self.0.read_gate);
        let mut offset = 0;
        while offset < buffer.len() {
            match self.read_locked(&mut buffer[offset..])? {
                0 => {
                    return Err(io::Error::new(
                        io::ErrorKind::UnexpectedEof,
                        "socket closed before the full buffer was read",
                    )
                    .into());
                }
                count => offset += count,
            }
        }
        Ok(())
    }

    fn read_locked(&self, buffer: &mut [u8]) -> TransportResult<usize> {
        if buffer.is_empty() {
            return Ok(0);
        }
        let mut shared = &self.0.stream;
        match self.socket_io(false, || shared.read(buffer)) {
            Ok(0) | Err(_) if self.0.closed.load(Ordering::Acquire) => Err(TransportError::Closed),
            result => result.map_err(Into::into),
        }
    }

    /// Writes the full buffer and reports local socket-write completion only.
    pub fn write_all_report(&self, buffer: &[u8]) -> Result<WriteProgress, WriteFailure> {
        let _guard = lock(&self.0.write_gate);
        let started = Instant::now();
        let mut bytes_written = 0;
        let mut shared = &self.0.stream;
        while bytes_written < buffer.len() {
            let failure = |error| WriteFailure {
                error,
                bytes_written,
                elapsed: started.elapsed(),
            };
            match self.socket_io(true, || shared.write(&buffer[bytes_written..])) {
                Ok(0) => {
                    return Err(failure(io::Error::new(
                        io::ErrorKind::WriteZero,
                        "socket accepted zero bytes",
                    )))
                }
                Ok(written) => bytes_written += written,
                Err(error) if error.kind() == io::ErrorKind::Interrupted => {}
                Err(error) => return Err(failure(error)),
            }
        }
        Ok(WriteProgress {
            bytes_written,
            elapsed: started.elapsed(),
        })
    }

    pub fn write_all(&self, buffer: &[u8]) -> TransportResult<()> {
        self.write_all_report(buffer)
            .map(|_| ())
            .map_err(|failure| TransportError::Io(failure.error))
    }

    pub fn shutdown(&self) -> TransportResult<()> {
        self.0.closed.store(true, Ordering::Release);
        match self.0.stream.shutdown(Shutdown::Both) {
            Ok(()) => Ok(()),
            Err(error) if error.kind() == io::ErrorKind::NotConnected => Ok(()),
            Err(error) => Err(error.into()),
        }
    }

    pub fn set_blocking(&self, blocking: bool) -> TransportResult<()> {
        #[cfg(not(windows))]
        self.0.stream.set_nonblocking(!blocking)?;
        self.0.blocking.store(blocking, Ordering::Release);
        Ok(())
    }

    pub fn is_blocking(&self) -> bool {
        self.0.blocking.load(Ordering::Acquire)
    }

    pub fn nodelay(&self) -> TransportResult<bool> {
        self.0.stream.nodelay().map_err(Into::into)
    }

    pub fn set_nodelay(&self, nodelay: bool) -> TransportResult<()> {
        self.0.stream.set_nodelay(nodelay).map_err(Into::into)
    }

    pub fn set_read_timeout(&self, timeout: Option<Duration>) -> TransportResult<()> {
        self.0.stream.set_read_timeout(timeout).map_err(Into::into)
    }

    pub fn set_write_timeout(&self, timeout: Option<Duration>) -> TransportResult<()> {
        self.0.stream.set_write_timeout(timeout).map_err(Into::into)
    }

    pub fn local_addr(&self) -> TransportResult<SocketAddr> {
        self.0.stream.local_addr().map_err(Into::into)
    }

    pub fn peer_addr(&self) -> TransportResult<SocketAddr> {
        self.0.stream.peer_addr().map_err(Into::into)
    }

    fn ensure_open(&self) -> io::Result<()> {
        if self.0.closed.load(Ordering::Acquire) {
            return Err(io::Error::new(
                io::ErrorKind::BrokenPipe,
                "socket is shut down",
            ));
        }
        Ok(())
    }

    fn socket_io(
        &self,
        _writable: bool,
        mut operation: impl FnMut() -> io::Result<usize>,
    ) -> io::Result<usize> {
        let mut attempt = || {
            self.ensure_open()?;
            operation()
        };
        // The Windows socket is always nonblocking. Ready I/O needs neither a timeout
        // query nor a WSAPoll call. Unix uses the configured OS blocking mode directly.
        let result = attempt();
        #[cfg(windows)]
        if self.should_wait(&result) {
            return self.wait_for_io(_writable, attempt);
        }
        result
    }

    #[cfg(windows)]
    fn should_wait(&self, result: &io::Result<usize>) -> bool {
        matches!(result, Err(error) if error.kind() == io::ErrorKind::WouldBlock && self.is_blocking())
    }

    #[cfg(windows)]
    fn wait_for_io(
        &self,
        writable: bool,
        mut attempt: impl FnMut() -> io::Result<usize>,
    ) -> io::Result<usize> {
        let started = Instant::now();
        let (events, timeout) = if writable {
            (WRITE, self.0.stream.write_timeout()?)
        } else {
            (READ, self.0.stream.read_timeout()?)
        };
        loop {
            self.ensure_open()?;
            let remaining = timeout.map_or(WINDOWS_IO_POLL_INTERVAL, |limit| {
                limit
                    .saturating_sub(started.elapsed())
                    .min(WINDOWS_IO_POLL_INTERVAL)
            });
            if remaining.is_zero() {
                return Err(io::Error::new(
                    io::ErrorKind::TimedOut,
                    "socket I/O timed out",
                ));
            }
            if wait_for_event(&self.0.stream, events, remaining)? != 0 {
                let result = attempt();
                if !self.should_wait(&result) {
                    return result;
                }
                // Spurious readiness must not restart the timeout.
            }
        }
    }

    #[cfg(test)]
    pub(crate) fn lock_write_gate_for_test(&self) -> MutexGuard<'_, ()> {
        lock(&self.0.write_gate)
    }

    #[cfg(test)]
    pub(crate) fn abort_on_drop_for_test(&self) -> io::Result<()> {
        SockRef::from(&self.0.stream).set_linger(Some(Duration::ZERO))
    }
}
