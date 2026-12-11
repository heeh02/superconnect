use crate::socket::poll_timeout_ms;
use std::{
    io, mem::size_of, net::TcpListener as StdTcpListener, os::windows::io::AsRawSocket,
    time::Duration,
};

pub(crate) const POLLRDNORM: i16 = 0x0100;
pub(crate) const POLLWRNORM: i16 = 0x0010;
pub(crate) const POLLERR: i16 = 0x0001;
pub(crate) const POLLHUP: i16 = 0x0002;
const POLLNVAL: i16 = 0x0004;

#[repr(C)]
struct WsaPollFd {
    socket: usize,
    events: i16,
    revents: i16,
}

#[link(name = "Ws2_32")]
extern "system" {
    fn WSAGetLastError() -> i32;
    fn WSAPoll(descriptors: *mut WsaPollFd, count: u32, timeout: i32) -> i32;
}

pub(crate) fn wait_for_event(
    socket: &impl AsRawSocket,
    events: i16,
    timeout: Duration,
) -> io::Result<i16> {
    let mut descriptor = WsaPollFd {
        socket: socket.as_raw_socket() as usize,
        events,
        revents: 0,
    };
    // SAFETY: descriptor is a valid WSAPOLLFD and remains writable for the duration of WSAPoll.
    let result = unsafe { WSAPoll(&mut descriptor, 1, poll_timeout_ms(timeout)) };
    if result == 0 {
        return Ok(0);
    }
    if result < 0 {
        // SAFETY: WSAGetLastError has no arguments and returns this thread's Winsock error.
        let error = io::Error::from_raw_os_error(unsafe { WSAGetLastError() });
        return if error.kind() == io::ErrorKind::Interrupted || error.raw_os_error() == Some(10004)
        {
            Ok(0)
        } else {
            Err(error)
        };
    }
    if descriptor.revents & POLLNVAL != 0 {
        return Err(io::Error::new(
            io::ErrorKind::NotConnected,
            "WSAPoll reported an invalid socket",
        ));
    }
    Ok(descriptor.revents)
}

pub(crate) fn set_exclusive_address_use(listener: &StdTcpListener) -> io::Result<()> {
    const SOL_SOCKET: i32 = 0xffff;
    const SO_EXCLUSIVEADDRUSE: i32 = -5;

    #[link(name = "Ws2_32")]
    extern "system" {
        fn setsockopt(
            socket: usize,
            level: i32,
            option: i32,
            value: *const i8,
            value_length: i32,
        ) -> i32;
    }

    let exclusive: i32 = 1;
    // SAFETY: listener owns a live Winsock SOCKET and exclusive points to a valid i32.
    let result = unsafe {
        setsockopt(
            listener.as_raw_socket() as usize,
            SOL_SOCKET,
            SO_EXCLUSIVEADDRUSE,
            (&exclusive as *const i32).cast(),
            size_of::<i32>() as i32,
        )
    };
    if result == 0 {
        Ok(())
    } else {
        // SAFETY: read the error from the failed Winsock operation on this thread.
        Err(io::Error::from_raw_os_error(unsafe { WSAGetLastError() }))
    }
}
