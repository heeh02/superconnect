use super::*;
use crate::{BoundedWriter, QueueLimits, SubmitError};
use std::{ptr, time::Duration};

pub struct ScTransportWriterHandleV1 {
    writer: BoundedWriter,
    max_bytes: usize,
}

/// # Safety
/// Keep the stream live and give `output` an exclusive, disjoint writer handle slot
/// for the call. The writer takes its own reference to the stream.
#[no_mangle]
pub unsafe extern "C" fn sc_transport_writer_new_v1(
    stream: *const ScTransportStreamHandleV1,
    max_items: usize,
    max_bytes: usize,
    output: *mut *mut ScTransportWriterHandleV1,
) -> ScTransportStatusV1 {
    ffi_guard(|| unsafe {
        let output = match init_output(output, ptr::null_mut()) {
            Ok(value) => value,
            Err(status) => return status,
        };
        let stream = match input_ref(stream) {
            Ok(value) => value,
            Err(status) => return status,
        };
        let writer = match BoundedWriter::new(
            stream.stream.clone_owned(),
            QueueLimits {
                max_items,
                max_bytes,
            },
        ) {
            Ok(value) => value,
            Err(error) => return io_status(&error),
        };
        *output = Box::into_raw(Box::new(ScTransportWriterHandleV1 { writer, max_bytes }));
        STATUS_OK
    })
}

/// # Safety
/// Keep the writer live. For lengths from 1 through `isize::MAX`, keep `length` initialized
/// bytes readable and unchanged in one allocation at `buffer` until return. A zero length
/// permits a null buffer.
#[no_mangle]
pub unsafe extern "C" fn sc_transport_writer_submit_v1(
    handle: *const ScTransportWriterHandleV1,
    token: u64,
    buffer: *const u8,
    length: usize,
) -> ScTransportStatusV1 {
    ffi_guard(|| unsafe {
        let handle = match input_ref(handle) {
            Ok(value) => value,
            Err(status) => return status,
        };
        if length > handle.max_bytes {
            return STATUS_TOO_LARGE;
        }
        let source = match read_slice(buffer, length) {
            Ok(value) => value,
            Err(status) => return status,
        };
        // Admit and charge a single FIFO operation under one lock. Full, duplicate and
        // closed submissions need no temporary allocation or payload copy.
        let slot = match handle.writer.admit(token, length) {
            Ok(slot) => slot,
            Err(error) => return submit_status(error),
        };
        let mut owned = Vec::new();
        if owned.try_reserve_exact(length).is_err() {
            return STATUS_IO_ERROR;
        }
        owned.extend_from_slice(source);
        slot.enqueue(owned);
        STATUS_OK
    })
}

/// # Safety
/// Keep the writer live and give `output` exclusive access to an initialized completion
/// disjoint from the handle for the entire wait.
#[no_mangle]
pub unsafe extern "C" fn sc_transport_writer_poll_v1(
    handle: *const ScTransportWriterHandleV1,
    timeout_ms: u32,
    output: *mut ScTransportCompletionV1,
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
            std::mem::size_of::<ScTransportCompletionV1>(),
        ) {
            return status;
        }
        let timeout = (timeout_ms != u32::MAX).then(|| Duration::from_millis(timeout_ms as u64));
        match handle.writer.poll_completion(timeout) {
            Some(completion) => {
                output.token = completion.token;
                output.status = completion_status(completion.status);
                output.reserved = 0;
                output.bytes_accepted = completion.bytes_accepted as u64;
                output.bytes_written = completion.bytes_written as u64;
                output.queue_wait_ns = completion.queue_wait_ns;
                output.write_ns = completion.write_ns;
                output.os_error = completion.os_error;
                output.reserved2 = 0;
                STATUS_OK
            }
            None => STATUS_EMPTY,
        }
    })
}

/// # Safety
/// Keep the writer live and give `output` exclusive access to an initialized queue snapshot
/// disjoint from the handle until return.
#[no_mangle]
pub unsafe extern "C" fn sc_transport_writer_snapshot_v1(
    handle: *const ScTransportWriterHandleV1,
    output: *mut ScTransportQueueSnapshotV1,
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
            std::mem::size_of::<ScTransportQueueSnapshotV1>(),
        ) {
            return status;
        }
        let snapshot = handle.writer.snapshot();
        output.queued_items = snapshot.queued_items as u64;
        output.queued_bytes = snapshot.queued_bytes as u64;
        output.in_flight_items = snapshot.in_flight_items as u64;
        output.in_flight_bytes = snapshot.in_flight_bytes as u64;
        output.completion_items = snapshot.completion_items as u64;
        output.outstanding_items = snapshot.outstanding_items as u64;
        output.outstanding_bytes = snapshot.outstanding_bytes as u64;
        STATUS_OK
    })
}

/// # Safety
/// Keep the writer live until return. Concurrent submissions and polls may be active.
#[no_mangle]
pub unsafe extern "C" fn sc_transport_writer_shutdown_v1(
    handle: *const ScTransportWriterHandleV1,
) -> ScTransportStatusV1 {
    ffi_guard(|| unsafe {
        let handle = match input_ref(handle) {
            Ok(value) => value,
            Err(status) => return status,
        };
        handle.writer.shutdown();
        STATUS_OK
    })
}

/// # Safety
/// Pass null or a live writer handle exactly once, after all calls using it (including
/// submission, polling and shutdown) have returned. Never use the released handle again.
#[no_mangle]
pub unsafe extern "C" fn sc_transport_writer_free_v1(
    handle: *mut ScTransportWriterHandleV1,
) -> ScTransportStatusV1 {
    ffi_guard(|| {
        if handle.is_null() {
            return STATUS_OK;
        }
        // SAFETY: no concurrent writer API call may reference this live handle.
        unsafe { drop(Box::from_raw(handle)) };
        STATUS_OK
    })
}

fn submit_status(error: SubmitError) -> u32 {
    match error {
        SubmitError::Closed => STATUS_CLOSED,
        SubmitError::QueueFull => STATUS_QUEUE_FULL,
        SubmitError::TooLarge => STATUS_TOO_LARGE,
        SubmitError::DuplicateToken => STATUS_DUPLICATE_TOKEN,
    }
}

use super::streams::ScTransportStreamHandleV1;
