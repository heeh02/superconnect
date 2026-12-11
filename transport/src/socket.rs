#[cfg(windows)]
use crate::socket_windows::{
    set_exclusive_address_use, wait_for_event, POLLERR, POLLHUP, POLLRDNORM as READ,
    POLLWRNORM as WRITE,
};
#[cfg(unix)]
use libc::{POLLERR, POLLHUP, POLLIN as READ, POLLOUT as WRITE};
use socket2::{Domain, Protocol, SockAddr, SockRef, Socket, Type};
use std::{
    io,
    net::{SocketAddr, TcpListener as StdTcpListener},
    sync::{
        atomic::{AtomicBool, Ordering},
        Arc, Mutex, MutexGuard,
    },
    time::{Duration, Instant},
};

pub type TransportResult<T> = Result<T, TransportError>;
const MAX_CANCEL_POLL_INTERVAL: Duration = Duration::from_millis(100);
mod stream;
pub use stream::{TcpStream, WriteFailure, WriteProgress};

#[derive(Debug)]
pub enum TransportError {
    Io(io::Error),
    Cancelled,
    Closed,
}

impl std::fmt::Display for TransportError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Self::Io(error) => write!(f, "TCP transport I/O failed: {error}"),
            Self::Cancelled => f.write_str("TCP operation cancelled"),
            Self::Closed => f.write_str("TCP transport is closed"),
        }
    }
}

impl std::error::Error for TransportError {
    fn source(&self) -> Option<&(dyn std::error::Error + 'static)> {
        match self {
            Self::Io(error) => Some(error),
            Self::Cancelled | Self::Closed => None,
        }
    }
}

impl From<io::Error> for TransportError {
    fn from(value: io::Error) -> Self {
        Self::Io(value)
    }
}

pub(crate) fn lock<T>(mutex: &Mutex<T>) -> MutexGuard<'_, T> {
    mutex
        .lock()
        .unwrap_or_else(std::sync::PoisonError::into_inner)
}

/// A one-way cancellation signal. Clones observe the same cancellation state.
#[derive(Clone, Default)]
pub struct CancelToken(Arc<AtomicBool>);

impl CancelToken {
    pub fn new() -> Self {
        Self::default()
    }

    pub fn cancel(&self) {
        self.0.store(true, Ordering::Release);
    }

    pub fn is_cancelled(&self) -> bool {
        self.0.load(Ordering::Acquire)
    }

    fn check(&self) -> TransportResult<()> {
        if self.is_cancelled() {
            return Err(TransportError::Cancelled);
        }
        Ok(())
    }
}

#[derive(Clone, Copy, Debug)]
pub struct StreamOptions {
    /// TCP_NODELAY is enabled by default on connected and accepted streams.
    pub nodelay: bool,
    /// Logical blocking behavior; Windows uses readiness waits with a nonblocking OS socket so
    /// shutdown can stop an outstanding read or write.
    pub blocking: bool,
    /// None means an OS-level infinite timeout.
    pub read_timeout: Option<Duration>,
    /// None means an OS-level infinite timeout.
    pub write_timeout: Option<Duration>,
}

impl Default for StreamOptions {
    fn default() -> Self {
        Self {
            nodelay: true,
            blocking: true,
            read_timeout: None,
            write_timeout: None,
        }
    }
}

#[derive(Clone, Copy, Debug)]
pub struct ConnectOptions {
    pub timeout: Duration,
    pub cancellation_poll_interval: Duration,
    pub stream: StreamOptions,
}

impl ConnectOptions {
    pub fn new(timeout: Duration) -> Self {
        Self {
            timeout,
            cancellation_poll_interval: Duration::from_millis(25),
            stream: StreamOptions::default(),
        }
    }
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum AddressPolicy {
    /// Use SO_EXCLUSIVEADDRUSE on Windows and disable address reuse elsewhere.
    Exclusive,
    /// Set SO_REUSEADDR explicitly. This is opt-in and has platform-specific semantics.
    AllowReuse,
}

#[derive(Clone, Copy, Debug)]
pub struct ListenerOptions {
    pub backlog: u32,
    pub accept_poll_interval: Duration,
    pub address_policy: AddressPolicy,
    pub accepted_stream: StreamOptions,
}

impl Default for ListenerOptions {
    fn default() -> Self {
        Self {
            backlog: 128,
            accept_poll_interval: Duration::from_millis(10),
            address_policy: AddressPolicy::Exclusive,
            accepted_stream: StreamOptions::default(),
        }
    }
}

// All callers cap waits at 100 ms. Keep a sub-millisecond remainder from busy polling.
pub(crate) fn poll_timeout_ms(timeout: Duration) -> i32 {
    timeout.as_millis().clamp(1, i32::MAX as u128) as i32
}

#[cfg(unix)]
fn wait_for_event(
    socket: &impl std::os::fd::AsRawFd,
    events: i16,
    timeout: Duration,
) -> io::Result<i16> {
    let mut descriptor = libc::pollfd {
        fd: socket.as_raw_fd(),
        events,
        revents: 0,
    };
    // SAFETY: socket stays live and poll has exclusive access to this one descriptor.
    let result = unsafe { libc::poll(&mut descriptor, 1, poll_timeout_ms(timeout)) };
    if result < 0 {
        let error = io::Error::last_os_error();
        return if error.kind() == io::ErrorKind::Interrupted {
            Ok(0)
        } else {
            Err(error)
        };
    }
    if descriptor.revents & libc::POLLNVAL != 0 {
        return Err(io::ErrorKind::NotConnected.into());
    }
    Ok(descriptor.revents)
}

#[cfg(any(unix, windows))]
fn connect_is_ready(socket: &Socket, timeout: Duration) -> io::Result<bool> {
    // Winsock may already report a peer address during the handshake. Wait for an actual
    // completion event, including readable completion, before configuring TCP_NODELAY.
    let events = wait_for_event(socket, READ | WRITE, timeout)?;
    if events == 0 {
        return Ok(false);
    }
    if let Some(error) = socket.take_error()? {
        return Err(error);
    }
    if events & (POLLERR | POLLHUP) != 0 {
        return Err(io::Error::other(
            "connect poll signaled failure without SO_ERROR",
        ));
    }
    Ok(events & (READ | WRITE) != 0)
}

fn wait_for_connect(
    options: ConnectOptions,
    cancel: &CancelToken,
    mut wait: impl FnMut(Duration) -> io::Result<bool>,
) -> TransportResult<()> {
    let started = Instant::now();
    let mut ready = false;
    loop {
        cancel.check()?;
        let remaining = options.timeout.saturating_sub(started.elapsed());
        if remaining.is_zero() {
            return Err(io::Error::new(io::ErrorKind::TimedOut, "connect deadline elapsed").into());
        }
        if ready {
            return Ok(());
        }
        ready = wait(remaining.min(options.cancellation_poll_interval))?;
    }
}

fn is_connect_pending(error: &io::Error) -> bool {
    if matches!(
        error.kind(),
        io::ErrorKind::WouldBlock | io::ErrorKind::Interrupted
    ) {
        return true;
    }
    #[cfg(unix)]
    return matches!(
        error.raw_os_error(),
        Some(libc::EINPROGRESS | libc::EALREADY)
    );
    #[cfg(windows)]
    return matches!(error.raw_os_error(), Some(10035 | 10036 | 10037));
    #[cfg(not(any(unix, windows)))]
    false
}

#[cfg(not(any(unix, windows)))]
fn connect_is_ready(socket: &Socket, timeout: Duration) -> io::Result<bool> {
    if let Some(error) = socket.take_error()? {
        return Err(error);
    }
    match socket.peer_addr() {
        Ok(_) => Ok(true),
        Err(error) if is_connect_pending(&error) || error.kind() == io::ErrorKind::NotConnected => {
            std::thread::sleep(timeout);
            Ok(false)
        }
        Err(error) => Err(error),
    }
}

struct ListenerInner {
    listener: StdTcpListener,
    options: ListenerOptions,
}

/// An owned numeric-address listener. Accept always polls so cancellation stays bounded.
#[derive(Clone)]
pub struct TcpListener(Arc<ListenerInner>);

impl TcpListener {
    pub fn bind(address: SocketAddr, options: ListenerOptions) -> io::Result<Self> {
        if options.backlog == 0 || options.backlog > i32::MAX as u32 {
            return Err(io::Error::new(
                io::ErrorKind::InvalidInput,
                "invalid listen backlog",
            ));
        }
        if options.accept_poll_interval.is_zero()
            || options.accept_poll_interval > MAX_CANCEL_POLL_INTERVAL
        {
            return Err(io::Error::new(
                io::ErrorKind::InvalidInput,
                "accept poll interval must be 1-100 ms",
            ));
        }
        let socket = Socket::new(
            Domain::for_address(address),
            Type::STREAM,
            Some(Protocol::TCP),
        )?;
        let listener: StdTcpListener = socket.into();
        {
            let socket = SockRef::from(&listener);
            socket.set_reuse_address(options.address_policy == AddressPolicy::AllowReuse)?;
            #[cfg(windows)]
            if options.address_policy == AddressPolicy::Exclusive {
                set_exclusive_address_use(&listener)?;
            }
            if address.is_ipv6() {
                socket.set_only_v6(false)?;
            }
            socket.bind(&SockAddr::from(address))?;
            socket.listen(options.backlog as i32)?;
            socket.set_nonblocking(true)?;
        }
        Ok(Self(Arc::new(ListenerInner { listener, options })))
    }

    pub fn local_addr(&self) -> io::Result<SocketAddr> {
        self.0.listener.local_addr()
    }

    pub fn accept(&self, cancel: &CancelToken) -> TransportResult<(TcpStream, SocketAddr)> {
        let interval = self.0.options.accept_poll_interval;
        loop {
            cancel.check()?;
            match self.0.listener.accept() {
                Ok((stream, address)) => {
                    cancel.check()?;
                    // Explicitly restore the configured accepted-socket mode on Windows too.
                    let stream = TcpStream::from_std(stream, self.0.options.accepted_stream)?;
                    return Ok((stream, address));
                }
                Err(error) if error.kind() == io::ErrorKind::WouldBlock => {
                    #[cfg(any(unix, windows))]
                    while wait_for_event(&self.0.listener, READ, interval)? == 0 {
                        cancel.check()?;
                    }
                    #[cfg(not(any(unix, windows)))]
                    std::thread::sleep(interval);
                }
                Err(error) if error.kind() == io::ErrorKind::Interrupted => {}
                Err(error) => return Err(error.into()),
            }
        }
    }
}

#[cfg(test)]
#[path = "socket_tests.rs"]
mod tests;
