//! Versioned transport C ABI. Rust callers should normally use the safe crate-level API.
//!
//! Calling a raw-pointer export directly from Rust requires an unsafe block, even when
//! passing null to a free operation.
//!
//! ```compile_fail,E0133
//! superconnect_transport::ffi::sc_transport_stream_free_v1(std::ptr::null_mut());
//! ```
//!
//! # Pointer requirements
//! For the entire call, non-null pointers must be aligned and valid for their declared types.
//! Inputs must be initialized and remain readable and immutable. Outputs must be exclusively
//! writable and disjoint from all other arguments. Initialize versioned output structs before
//! use. Handle slots and byte counts are initialized by the callee.
//!
//! Use only opaque handles issued by this ABI. Keep them alive until all calls using them
//! return, then release each at most once. A null required pointer is rejected. Optional null
//! pointers and the null-safe free operations are documented on their respective functions.

use crate::{AddressPolicy, ListenerOptions, StreamOptions, TransportError};
use std::{
    mem::MaybeUninit,
    net::{Ipv4Addr, Ipv6Addr, SocketAddr, SocketAddrV4, SocketAddrV6},
    panic::{catch_unwind, AssertUnwindSafe},
    time::Duration,
};

pub const API_VERSION_V1: u32 = 1;
pub const STATUS_OK: u32 = 0;
pub const STATUS_INVALID_ARGUMENT: u32 = 1;
pub const STATUS_IO_ERROR: u32 = 2;
pub const STATUS_TIMEOUT: u32 = 3;
pub const STATUS_CANCELLED: u32 = 4;
pub const STATUS_WOULD_BLOCK: u32 = 5;
pub const STATUS_QUEUE_FULL: u32 = 6;
pub const STATUS_TOO_LARGE: u32 = 7;
pub const STATUS_DUPLICATE_TOKEN: u32 = 8;
pub const STATUS_CLOSED: u32 = 9;
pub const STATUS_EMPTY: u32 = 10;
pub const STATUS_INTERNAL_PANIC: u32 = 11;

pub const FAMILY_IPV4: u32 = 4;
pub const FAMILY_IPV6: u32 = 6;
pub const STREAM_BLOCKING: u32 = 1;
pub const STREAM_NODELAY: u32 = 2;
pub const ADDRESS_EXCLUSIVE: u32 = 0;
pub const ADDRESS_ALLOW_REUSE: u32 = 1;
pub const COMPLETION_WRITTEN: u32 = 0;
pub const COMPLETION_FAILED: u32 = 1;
pub const COMPLETION_CANCELLED: u32 = 2;

#[repr(C)]
#[derive(Clone, Copy)]
pub struct ScTransportEndpointV1 {
    pub struct_size: u32,
    pub api_version: u32,
    pub family: u32,
    pub port: u16,
    pub reserved: u16,
    pub scope_id: u32,
    pub address: [u8; 16],
}

#[repr(C)]
#[derive(Clone, Copy)]
pub struct ScTransportStreamOptionsV1 {
    pub struct_size: u32,
    pub api_version: u32,
    pub flags: u32,
    pub read_timeout_ms: u32,
    pub write_timeout_ms: u32,
}

#[repr(C)]
#[derive(Clone, Copy)]
pub struct ScTransportListenOptionsV1 {
    pub struct_size: u32,
    pub api_version: u32,
    pub backlog: u32,
    pub accept_poll_interval_ms: u32,
    pub address_policy: u32,
    pub accepted_stream_flags: u32,
    pub read_timeout_ms: u32,
    pub write_timeout_ms: u32,
}

#[repr(C)]
#[derive(Clone, Copy)]
pub struct ScTransportWriteReportV1 {
    pub struct_size: u32,
    pub api_version: u32,
    pub status: u32,
    pub reserved: u32,
    pub bytes_accepted: u64,
    pub bytes_written: u64,
    pub elapsed_ns: u64,
    pub os_error: i32,
    pub reserved2: u32,
}

#[repr(C)]
#[derive(Clone, Copy)]
pub struct ScTransportCompletionV1 {
    pub struct_size: u32,
    pub api_version: u32,
    pub token: u64,
    pub status: u32,
    pub reserved: u32,
    pub bytes_accepted: u64,
    pub bytes_written: u64,
    pub queue_wait_ns: u64,
    pub write_ns: u64,
    pub os_error: i32,
    pub reserved2: u32,
}

#[repr(C)]
#[derive(Clone, Copy)]
pub struct ScTransportQueueSnapshotV1 {
    pub struct_size: u32,
    pub api_version: u32,
    pub queued_items: u64,
    pub queued_bytes: u64,
    pub in_flight_items: u64,
    pub in_flight_bytes: u64,
    pub completion_items: u64,
    pub outstanding_items: u64,
    pub outstanding_bytes: u64,
}

pub type ScTransportStatusV1 = u32;

pub(crate) fn ffi_guard(action: impl FnOnce() -> ScTransportStatusV1) -> ScTransportStatusV1 {
    catch_unwind(AssertUnwindSafe(action)).unwrap_or(STATUS_INTERNAL_PANIC)
}

pub(crate) fn validate_header(
    struct_size: u32,
    api_version: u32,
    minimum: usize,
) -> Result<(), u32> {
    if (struct_size as usize) < minimum || api_version != API_VERSION_V1 {
        Err(STATUS_INVALID_ARGUMENT)
    } else {
        Ok(())
    }
}

pub(crate) unsafe fn input_ref<'a, T>(pointer: *const T) -> Result<&'a T, u32> {
    if pointer.is_null() {
        Err(STATUS_INVALID_ARGUMENT)
    } else {
        // SAFETY: the ABI caller guarantees a readable object of the declared type.
        Ok(unsafe { &*pointer })
    }
}

pub(crate) unsafe fn output_ref<'a, T>(pointer: *mut T) -> Result<&'a mut T, u32> {
    if pointer.is_null() {
        Err(STATUS_INVALID_ARGUMENT)
    } else {
        // SAFETY: the caller grants exclusive access to an initialized value of type T.
        Ok(unsafe { &mut *pointer })
    }
}

unsafe fn init_output<'a, T: Copy>(pointer: *mut T, initial: T) -> Result<&'a mut T, u32> {
    // SAFETY: the caller grants exclusive, aligned storage. The previous contents of a C
    // output slot may be uninitialized, so write the initial value before borrowing a T.
    let slot = unsafe { output_ref(pointer.cast::<MaybeUninit<T>>())? };
    Ok(slot.write(initial))
}

pub(crate) unsafe fn read_slice<'a>(pointer: *const u8, length: usize) -> Result<&'a [u8], u32> {
    if length == 0 {
        return Ok(&[]);
    }
    if pointer.is_null() || length > isize::MAX as usize {
        return Err(STATUS_INVALID_ARGUMENT);
    }
    // SAFETY: the ABI caller guarantees length readable bytes at pointer for this call.
    Ok(unsafe { std::slice::from_raw_parts(pointer, length) })
}

pub(crate) unsafe fn write_slice<'a>(pointer: *mut u8, length: usize) -> Result<&'a mut [u8], u32> {
    if length == 0 {
        return Ok(&mut []);
    }
    if pointer.is_null() || length > isize::MAX as usize {
        return Err(STATUS_INVALID_ARGUMENT);
    }
    // SAFETY: the ABI caller guarantees exclusive access to length initialized bytes.
    Ok(unsafe { std::slice::from_raw_parts_mut(pointer, length) })
}

pub(crate) fn decode_endpoint(value: &ScTransportEndpointV1) -> Result<SocketAddr, u32> {
    validate_header(
        value.struct_size,
        value.api_version,
        std::mem::size_of::<ScTransportEndpointV1>(),
    )?;
    match value.family {
        FAMILY_IPV4
            if value.reserved == 0
                && value.scope_id == 0
                && value.address[4..].iter().all(|byte| *byte == 0) =>
        {
            Ok(SocketAddr::V4(SocketAddrV4::new(
                Ipv4Addr::new(
                    value.address[0],
                    value.address[1],
                    value.address[2],
                    value.address[3],
                ),
                value.port,
            )))
        }
        FAMILY_IPV6 if value.reserved == 0 => Ok(SocketAddr::V6(SocketAddrV6::new(
            Ipv6Addr::from(value.address),
            value.port,
            0,
            value.scope_id,
        ))),
        _ => Err(STATUS_INVALID_ARGUMENT),
    }
}

pub(crate) fn encode_endpoint(address: SocketAddr, output: &mut ScTransportEndpointV1) {
    output.struct_size = std::mem::size_of::<ScTransportEndpointV1>() as u32;
    output.api_version = API_VERSION_V1;
    output.reserved = 0;
    output.address = [0; 16];
    match address {
        SocketAddr::V4(value) => {
            output.family = FAMILY_IPV4;
            output.port = value.port();
            output.scope_id = 0;
            output.address[..4].copy_from_slice(&value.ip().octets());
        }
        SocketAddr::V6(value) => {
            output.family = FAMILY_IPV6;
            output.port = value.port();
            output.scope_id = value.scope_id();
            output.address = value.ip().octets();
        }
    }
}

pub(crate) fn decode_stream_options(
    value: Option<&ScTransportStreamOptionsV1>,
) -> Result<StreamOptions, u32> {
    let Some(value) = value else {
        return Ok(StreamOptions::default());
    };
    validate_header(
        value.struct_size,
        value.api_version,
        std::mem::size_of::<ScTransportStreamOptionsV1>(),
    )?;
    if value.flags & !(STREAM_BLOCKING | STREAM_NODELAY) != 0 {
        return Err(STATUS_INVALID_ARGUMENT);
    }
    Ok(StreamOptions {
        nodelay: value.flags & STREAM_NODELAY != 0,
        blocking: value.flags & STREAM_BLOCKING != 0,
        read_timeout: timeout_from_ms(value.read_timeout_ms),
        write_timeout: timeout_from_ms(value.write_timeout_ms),
    })
}

pub(crate) fn decode_listen_options(
    value: &ScTransportListenOptionsV1,
) -> Result<ListenerOptions, u32> {
    validate_header(
        value.struct_size,
        value.api_version,
        std::mem::size_of::<ScTransportListenOptionsV1>(),
    )?;
    if value.accepted_stream_flags & !(STREAM_BLOCKING | STREAM_NODELAY) != 0 {
        return Err(STATUS_INVALID_ARGUMENT);
    }
    let address_policy = match value.address_policy {
        ADDRESS_EXCLUSIVE => AddressPolicy::Exclusive,
        ADDRESS_ALLOW_REUSE => AddressPolicy::AllowReuse,
        _ => return Err(STATUS_INVALID_ARGUMENT),
    };
    Ok(ListenerOptions {
        backlog: value.backlog,
        accept_poll_interval: Duration::from_millis(value.accept_poll_interval_ms as u64),
        address_policy,
        accepted_stream: StreamOptions {
            nodelay: value.accepted_stream_flags & STREAM_NODELAY != 0,
            blocking: value.accepted_stream_flags & STREAM_BLOCKING != 0,
            read_timeout: timeout_from_ms(value.read_timeout_ms),
            write_timeout: timeout_from_ms(value.write_timeout_ms),
        },
    })
}

fn timeout_from_ms(milliseconds: u32) -> Option<Duration> {
    (milliseconds != 0).then(|| Duration::from_millis(milliseconds as u64))
}

pub(crate) fn transport_status(error: &TransportError) -> u32 {
    match error {
        TransportError::Cancelled => STATUS_CANCELLED,
        TransportError::Closed => STATUS_CLOSED,
        TransportError::Io(error) => io_status(error),
    }
}

pub(crate) fn io_status(error: &std::io::Error) -> u32 {
    match error.kind() {
        std::io::ErrorKind::TimedOut => STATUS_TIMEOUT,
        std::io::ErrorKind::WouldBlock => STATUS_WOULD_BLOCK,
        _ => STATUS_IO_ERROR,
    }
}

pub(crate) fn completion_status(status: crate::CompletionStatus) -> u32 {
    match status {
        crate::CompletionStatus::Written => COMPLETION_WRITTEN,
        crate::CompletionStatus::Failed => COMPLETION_FAILED,
        crate::CompletionStatus::Cancelled => COMPLETION_CANCELLED,
    }
}

mod streams;
mod writers;

pub use streams::*;
pub use writers::*;

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn byte_ranges_reject_oversize_before_borrowing_and_accept_empty_null() {
        let mut byte = 0;
        let oversized = isize::MAX as usize + 1;
        // SAFETY: oversized ranges are rejected before touching storage. Empty ranges
        // never borrow the supplied pointers, which may be null.
        unsafe {
            assert_eq!(read_slice(&byte, oversized), Err(STATUS_INVALID_ARGUMENT));
            assert_eq!(
                write_slice(&mut byte, oversized),
                Err(STATUS_INVALID_ARGUMENT)
            );
            assert!(read_slice(std::ptr::null(), 0).unwrap().is_empty());
            assert!(write_slice(std::ptr::null_mut(), 0).unwrap().is_empty());
        }
    }

    #[test]
    fn invalid_arguments_initialize_handle_and_count_slots() {
        use std::ptr::{null, null_mut};
        let mut stream = MaybeUninit::uninit();
        let mut count = MaybeUninit::uninit();
        // SAFETY: both exclusive slots are initialized by the ABI even on argument
        // rejection. No pointer input is dereferenced on these error paths.
        unsafe {
            assert_eq!(
                sc_transport_connect_v1(null(), null(), 0, null(), stream.as_mut_ptr()),
                STATUS_INVALID_ARGUMENT
            );
            assert!(stream.assume_init().is_null());
            assert_eq!(
                sc_transport_stream_read_v1(null(), null_mut(), 0, count.as_mut_ptr()),
                STATUS_INVALID_ARGUMENT
            );
            assert_eq!(count.assume_init(), 0);
        }
    }

    #[test]
    fn c_struct_layout_matches_the_checked_header_sizes() {
        assert_eq!(std::mem::size_of::<ScTransportEndpointV1>(), 36);
        assert_eq!(std::mem::size_of::<ScTransportStreamOptionsV1>(), 20);
        assert_eq!(std::mem::size_of::<ScTransportListenOptionsV1>(), 32);
        assert_eq!(std::mem::size_of::<ScTransportWriteReportV1>(), 48);
        assert_eq!(std::mem::size_of::<ScTransportCompletionV1>(), 64);
        assert_eq!(std::mem::size_of::<ScTransportQueueSnapshotV1>(), 64);
    }
}
