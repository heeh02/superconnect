use super::*;
use crate::{CancelToken, ConnectOptions, TcpListener, TcpStream};
use std::{ptr, time::Duration};

pub struct ScTransportCancelHandleV1 {
    token: CancelToken,
}

pub struct ScTransportStreamHandleV1 {
    pub(crate) stream: TcpStream,
}

pub struct ScTransportListenerHandleV1 {
    listener: TcpListener,
}

#[no_mangle]
pub extern "C" fn sc_transport_api_version_v1() -> u32 {
    API_VERSION_V1
}

/// # Safety
/// Give `output` exclusive, aligned storage for one cancel handle pointer until return.
#[no_mangle]
pub unsafe extern "C" fn sc_transport_cancel_new_v1(
    output: *mut *mut ScTransportCancelHandleV1,
) -> ScTransportStatusV1 {
    ffi_guard(|| unsafe {
        let output = match init_output(output, ptr::null_mut()) {
            Ok(value) => value,
            Err(status) => return status,
        };
        *output = Box::into_raw(Box::new(ScTransportCancelHandleV1 {
            token: CancelToken::new(),
        }));
        STATUS_OK
    })
}

/// # Safety
/// Keep the cancel handle live for this call. It may be shared with a pending dial or accept.
#[no_mangle]
pub unsafe extern "C" fn sc_transport_cancel_v1(
    handle: *mut ScTransportCancelHandleV1,
) -> ScTransportStatusV1 {
    ffi_guard(|| unsafe {
        let handle = match input_ref(handle) {
            Ok(value) => value,
            Err(status) => return status,
        };
        handle.token.cancel();
        STATUS_OK
    })
}

/// # Safety
/// Pass null or a live cancel handle exactly once, after all dial, accept and cancel calls
/// using it have returned. Never use the released handle again.
#[no_mangle]
pub unsafe extern "C" fn sc_transport_cancel_free_v1(
    handle: *mut ScTransportCancelHandleV1,
) -> ScTransportStatusV1 {
    ffi_guard(|| {
        if handle.is_null() {
            return STATUS_OK;
        }
        // SAFETY: the caller passes a live handle returned by this crate and frees it once.
        unsafe { drop(Box::from_raw(handle)) };
        STATUS_OK
    })
}

/// # Safety
/// Keep `endpoint` and non-null `options` initialized and read-only until return. Keep any
/// non-null cancel handle live. Give `output` an exclusive, disjoint handle slot for the call.
#[no_mangle]
pub unsafe extern "C" fn sc_transport_connect_v1(
    endpoint: *const ScTransportEndpointV1,
    options: *const ScTransportStreamOptionsV1,
    timeout_ms: u32,
    cancel: *const ScTransportCancelHandleV1,
    output: *mut *mut ScTransportStreamHandleV1,
) -> ScTransportStatusV1 {
    ffi_guard(|| unsafe {
        let output = match init_output(output, ptr::null_mut()) {
            Ok(value) => value,
            Err(status) => return status,
        };
        if timeout_ms == 0 {
            return STATUS_INVALID_ARGUMENT;
        }
        let endpoint = match input_ref(endpoint).and_then(decode_endpoint) {
            Ok(value) => value,
            Err(status) => return status,
        };
        let options =
            match input_ref_optional(options).and_then(|value| decode_stream_options(value)) {
                Ok(value) => value,
                Err(status) => return status,
            };
        let local_cancel;
        let cancel = if cancel.is_null() {
            local_cancel = CancelToken::new();
            &local_cancel
        } else {
            match input_ref(cancel) {
                Ok(value) => &value.token,
                Err(status) => return status,
            }
        };
        let mut connect = ConnectOptions::new(Duration::from_millis(timeout_ms as u64));
        connect.stream = options;
        match TcpStream::connect_numeric(endpoint, connect, cancel) {
            Ok(stream) => {
                *output = Box::into_raw(Box::new(ScTransportStreamHandleV1 { stream }));
                STATUS_OK
            }
            Err(error) => transport_status(&error),
        }
    })
}

unsafe fn input_ref_optional<'a, T>(pointer: *const T) -> Result<Option<&'a T>, u32> {
    if pointer.is_null() {
        Ok(None)
    } else {
        // SAFETY: the caller guarantees a readable optional object when non-null.
        unsafe { input_ref(pointer) }.map(Some)
    }
}

/// # Safety
/// Keep `endpoint` and `options` initialized and read-only for the call. Give `output`
/// an exclusive, disjoint listener handle slot.
#[no_mangle]
pub unsafe extern "C" fn sc_transport_listener_new_v1(
    endpoint: *const ScTransportEndpointV1,
    options: *const ScTransportListenOptionsV1,
    output: *mut *mut ScTransportListenerHandleV1,
) -> ScTransportStatusV1 {
    ffi_guard(|| unsafe {
        let output = match init_output(output, ptr::null_mut()) {
            Ok(value) => value,
            Err(status) => return status,
        };
        let endpoint = match input_ref(endpoint).and_then(decode_endpoint) {
            Ok(value) => value,
            Err(status) => return status,
        };
        let options = match input_ref(options).and_then(decode_listen_options) {
            Ok(value) => value,
            Err(status) => return status,
        };
        match TcpListener::bind(endpoint, options) {
            Ok(listener) => {
                *output = Box::into_raw(Box::new(ScTransportListenerHandleV1 { listener }));
                STATUS_OK
            }
            Err(error) => io_status(&error),
        }
    })
}

/// # Safety
/// Keep the listener live and give `output` exclusive access to an initialized endpoint
/// disjoint from the listener for the entire call.
#[no_mangle]
pub unsafe extern "C" fn sc_transport_listener_local_endpoint_v1(
    handle: *const ScTransportListenerHandleV1,
    output: *mut ScTransportEndpointV1,
) -> ScTransportStatusV1 {
    ffi_guard(|| unsafe {
        let handle = match input_ref(handle) {
            Ok(value) => value,
            Err(status) => return status,
        };
        let output = match output_ref(output) {
            Ok(value) => value,
            Err(status) => return status,
        };
        if let Err(status) = validate_header(
            output.struct_size,
            output.api_version,
            std::mem::size_of::<ScTransportEndpointV1>(),
        ) {
            return status;
        }
        match handle.listener.local_addr() {
            Ok(address) => {
                encode_endpoint(address, output);
                STATUS_OK
            }
            Err(error) => io_status(&error),
        }
    })
}

/// # Safety
/// Keep both the listener and cancel handle live until return. Provide an exclusive handle
/// slot for `output`. A non-null `peer_endpoint` must be initialized and exclusively writable.
/// Both outputs must be disjoint from one another and from the handles.
#[no_mangle]
pub unsafe extern "C" fn sc_transport_listener_accept_v1(
    handle: *const ScTransportListenerHandleV1,
    cancel: *const ScTransportCancelHandleV1,
    peer_endpoint: *mut ScTransportEndpointV1,
    output: *mut *mut ScTransportStreamHandleV1,
) -> ScTransportStatusV1 {
    ffi_guard(|| unsafe {
        let output = match init_output(output, ptr::null_mut()) {
            Ok(value) => value,
            Err(status) => return status,
        };
        let handle = match input_ref(handle) {
            Ok(value) => value,
            Err(status) => return status,
        };
        let cancel = match input_ref(cancel) {
            Ok(value) => &value.token,
            Err(status) => return status,
        };
        let peer_output = if peer_endpoint.is_null() {
            None
        } else {
            let output = match output_ref(peer_endpoint) {
                Ok(value) => value,
                Err(status) => return status,
            };
            if let Err(status) = validate_header(
                output.struct_size,
                output.api_version,
                std::mem::size_of::<ScTransportEndpointV1>(),
            ) {
                return status;
            }
            Some(output)
        };
        match handle.listener.accept(cancel) {
            Ok((stream, address)) => {
                if let Some(output) = peer_output {
                    encode_endpoint(address, output);
                }
                *output = Box::into_raw(Box::new(ScTransportStreamHandleV1 { stream }));
                STATUS_OK
            }
            Err(error) => transport_status(&error),
        }
    })
}

/// # Safety
/// Pass null or a live listener handle exactly once, after all calls using it (including
/// accept) have returned. Never use the released handle again.
#[no_mangle]
pub unsafe extern "C" fn sc_transport_listener_free_v1(
    handle: *mut ScTransportListenerHandleV1,
) -> ScTransportStatusV1 {
    ffi_guard(|| {
        if handle.is_null() {
            return STATUS_OK;
        }
        // SAFETY: no accept call may still reference this live handle.
        unsafe { drop(Box::from_raw(handle)) };
        STATUS_OK
    })
}

/// # Safety
/// Keep the stream live and provide an exclusive slot for `bytes_read`. For capacities
/// from 1 through `isize::MAX`, give `buffer` exclusive access to that many initialized
/// bytes in one allocation. Both outputs must stay disjoint from each other and the
/// handle until return. A zero capacity permits a null buffer.
#[no_mangle]
pub unsafe extern "C" fn sc_transport_stream_read_v1(
    handle: *const ScTransportStreamHandleV1,
    buffer: *mut u8,
    capacity: usize,
    bytes_read: *mut usize,
) -> ScTransportStatusV1 {
    ffi_guard(|| unsafe {
        let bytes_read = match init_output(bytes_read, 0) {
            Ok(value) => value,
            Err(status) => return status,
        };
        let handle = match input_ref(handle) {
            Ok(value) => value,
            Err(status) => return status,
        };
        let buffer = match write_slice(buffer, capacity) {
            Ok(value) => value,
            Err(status) => return status,
        };
        match handle.stream.read(buffer) {
            Ok(count) => {
                *bytes_read = count;
                STATUS_OK
            }
            Err(error) => transport_status(&error),
        }
    })
}

/// # Safety
/// Keep the stream live. For lengths from 1 through `isize::MAX`, keep `length` initialized
/// bytes readable and unchanged in one allocation at `buffer`. A zero length permits null.
/// Give `output` exclusive access to an initialized report disjoint from both until return.
#[no_mangle]
pub unsafe extern "C" fn sc_transport_stream_write_all_v1(
    handle: *const ScTransportStreamHandleV1,
    buffer: *const u8,
    length: usize,
    output: *mut ScTransportWriteReportV1,
) -> ScTransportStatusV1 {
    ffi_guard(|| unsafe {
        let output = match output_ref(output) {
            Ok(value) => value,
            Err(status) => return status,
        };
        if let Err(status) = validate_header(
            output.struct_size,
            output.api_version,
            std::mem::size_of::<ScTransportWriteReportV1>(),
        ) {
            return status;
        }
        let handle = match input_ref(handle) {
            Ok(value) => value,
            Err(status) => return status,
        };
        let buffer = match read_slice(buffer, length) {
            Ok(value) => value,
            Err(status) => return status,
        };
        output.status = STATUS_OK;
        output.reserved = 0;
        output.bytes_accepted = length as u64;
        output.bytes_written = 0;
        output.elapsed_ns = 0;
        output.os_error = 0;
        output.reserved2 = 0;
        match handle.stream.write_all_report(buffer) {
            Ok(progress) => {
                output.bytes_written = progress.bytes_written as u64;
                output.elapsed_ns = progress.elapsed.as_nanos().min(u64::MAX as u128) as u64;
                STATUS_OK
            }
            Err(failure) => {
                let status = io_status(&failure.error);
                output.status = status;
                output.bytes_written = failure.bytes_written as u64;
                output.elapsed_ns = failure.elapsed.as_nanos().min(u64::MAX as u128) as u64;
                output.os_error = failure.error.raw_os_error().unwrap_or(0);
                status
            }
        }
    })
}

/// # Safety
/// Keep the stream handle live until return. Concurrent reads and writes may be active.
#[no_mangle]
pub unsafe extern "C" fn sc_transport_stream_shutdown_v1(
    handle: *const ScTransportStreamHandleV1,
) -> ScTransportStatusV1 {
    ffi_guard(|| unsafe {
        let handle = match input_ref(handle) {
            Ok(value) => value,
            Err(status) => return status,
        };
        handle
            .stream
            .shutdown()
            .map_or_else(|error| transport_status(&error), |_| STATUS_OK)
    })
}

/// # Safety
/// Keep the stream handle live for the entire mode change.
#[no_mangle]
pub unsafe extern "C" fn sc_transport_stream_set_blocking_v1(
    handle: *const ScTransportStreamHandleV1,
    blocking: u32,
) -> ScTransportStatusV1 {
    ffi_guard(|| unsafe {
        if blocking > 1 {
            return STATUS_INVALID_ARGUMENT;
        }
        let handle = match input_ref(handle) {
            Ok(value) => value,
            Err(status) => return status,
        };
        handle
            .stream
            .set_blocking(blocking != 0)
            .map_or_else(|error| transport_status(&error), |_| STATUS_OK)
    })
}

/// # Safety
/// Keep the stream handle live for the entire socket option change.
#[no_mangle]
pub unsafe extern "C" fn sc_transport_stream_set_nodelay_v1(
    handle: *const ScTransportStreamHandleV1,
    nodelay: u32,
) -> ScTransportStatusV1 {
    ffi_guard(|| unsafe {
        if nodelay > 1 {
            return STATUS_INVALID_ARGUMENT;
        }
        let handle = match input_ref(handle) {
            Ok(value) => value,
            Err(status) => return status,
        };
        handle
            .stream
            .set_nodelay(nodelay != 0)
            .map_or_else(|error| transport_status(&error), |_| STATUS_OK)
    })
}

/// # Safety
/// Pass null or a live stream handle exactly once, after all calls using it (including
/// shutdown, reads and writes) have returned. Never use the released handle again.
#[no_mangle]
pub unsafe extern "C" fn sc_transport_stream_free_v1(
    handle: *mut ScTransportStreamHandleV1,
) -> ScTransportStatusV1 {
    ffi_guard(|| {
        if handle.is_null() {
            return STATUS_OK;
        }
        // SAFETY: no call may still reference this handle. Shutdown wakes concurrent socket I/O.
        let handle = unsafe { Box::from_raw(handle) };
        let _ = handle.stream.shutdown();
        drop(handle);
        STATUS_OK
    })
}
