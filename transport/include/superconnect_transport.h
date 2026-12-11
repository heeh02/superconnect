#ifndef SUPERCONNECT_TRANSPORT_H
#define SUPERCONNECT_TRANSPORT_H

#include <stddef.h>
#include <stdint.h>

#ifdef _WIN32
#define SC_TRANSPORT_CALL __cdecl
#else
#define SC_TRANSPORT_CALL
#endif

#ifdef __cplusplus
extern "C" {
#endif

#define SC_TRANSPORT_API_VERSION_V1 1u

typedef uint32_t ScTransportStatusV1;
enum {
    SC_TRANSPORT_OK = 0u,
    SC_TRANSPORT_INVALID_ARGUMENT = 1u,
    SC_TRANSPORT_IO_ERROR = 2u,
    SC_TRANSPORT_TIMEOUT = 3u,
    SC_TRANSPORT_CANCELLED = 4u,
    SC_TRANSPORT_WOULD_BLOCK = 5u,
    SC_TRANSPORT_QUEUE_FULL = 6u,
    SC_TRANSPORT_TOO_LARGE = 7u,
    SC_TRANSPORT_DUPLICATE_TOKEN = 8u,
    SC_TRANSPORT_CLOSED = 9u,
    SC_TRANSPORT_EMPTY = 10u,
    SC_TRANSPORT_INTERNAL_PANIC = 11u
};

enum {
    SC_TRANSPORT_FAMILY_IPV4 = 4u,
    SC_TRANSPORT_FAMILY_IPV6 = 6u,
    SC_TRANSPORT_STREAM_BLOCKING = 1u,
    SC_TRANSPORT_STREAM_NODELAY = 2u,
    SC_TRANSPORT_ADDRESS_EXCLUSIVE = 0u,
    SC_TRANSPORT_ADDRESS_ALLOW_REUSE = 1u,
    SC_TRANSPORT_COMPLETION_WRITTEN = 0u,
    SC_TRANSPORT_COMPLETION_FAILED = 1u,
    SC_TRANSPORT_COMPLETION_CANCELLED = 2u
};

typedef struct ScTransportEndpointV1 {
    uint32_t struct_size;
    uint32_t api_version;
    uint32_t family;
    uint16_t port;      /* Host byte order. */
    uint16_t reserved;
    uint32_t scope_id;  /* IPv6 scope; must be zero for IPv4. */
    uint8_t address[16]; /* IPv4 uses the first 4 bytes; remaining bytes must be zero. */
} ScTransportEndpointV1;

typedef struct ScTransportStreamOptionsV1 {
    uint32_t struct_size;
    uint32_t api_version;
    uint32_t flags;
    uint32_t read_timeout_ms;  /* Zero means no timeout. */
    uint32_t write_timeout_ms; /* Zero means no timeout. */
} ScTransportStreamOptionsV1;

typedef struct ScTransportListenOptionsV1 {
    uint32_t struct_size;
    uint32_t api_version;
    uint32_t backlog;
    uint32_t accept_poll_interval_ms;
    uint32_t address_policy;
    uint32_t accepted_stream_flags;
    uint32_t read_timeout_ms;
    uint32_t write_timeout_ms;
} ScTransportListenOptionsV1;

typedef struct ScTransportWriteReportV1 {
    uint32_t struct_size;
    uint32_t api_version;
    uint32_t status;
    uint32_t reserved;
    uint64_t bytes_accepted;
    uint64_t bytes_written;
    uint64_t elapsed_ns;
    int32_t os_error;
    uint32_t reserved2;
} ScTransportWriteReportV1;

typedef struct ScTransportCompletionV1 {
    uint32_t struct_size;
    uint32_t api_version;
    uint64_t token;
    uint32_t status;
    uint32_t reserved;
    uint64_t bytes_accepted;
    uint64_t bytes_written;
    uint64_t queue_wait_ns;
    uint64_t write_ns;
    int32_t os_error;
    uint32_t reserved2;
} ScTransportCompletionV1;

typedef struct ScTransportQueueSnapshotV1 {
    uint32_t struct_size;
    uint32_t api_version;
    uint64_t queued_items;
    uint64_t queued_bytes;
    uint64_t in_flight_items;
    uint64_t in_flight_bytes;
    uint64_t completion_items;
    uint64_t outstanding_items;
    uint64_t outstanding_bytes;
} ScTransportQueueSnapshotV1;

typedef struct ScTransportCancelHandleV1 ScTransportCancelHandleV1;
typedef struct ScTransportStreamHandleV1 ScTransportStreamHandleV1;
typedef struct ScTransportListenerHandleV1 ScTransportListenerHandleV1;
typedef struct ScTransportWriterHandleV1 ScTransportWriterHandleV1;

#define SC_TRANSPORT_ENDPOINT_V1_INIT \
    { (uint32_t)sizeof(ScTransportEndpointV1), SC_TRANSPORT_API_VERSION_V1, 0u, 0u, 0u, 0u, {0} }
#define SC_TRANSPORT_STREAM_OPTIONS_V1_INIT \
    { (uint32_t)sizeof(ScTransportStreamOptionsV1), SC_TRANSPORT_API_VERSION_V1, \
      SC_TRANSPORT_STREAM_BLOCKING | SC_TRANSPORT_STREAM_NODELAY, 0u, 0u }
#define SC_TRANSPORT_LISTEN_OPTIONS_V1_INIT \
    { (uint32_t)sizeof(ScTransportListenOptionsV1), SC_TRANSPORT_API_VERSION_V1, \
      128u, 10u, SC_TRANSPORT_ADDRESS_EXCLUSIVE, \
      SC_TRANSPORT_STREAM_BLOCKING | SC_TRANSPORT_STREAM_NODELAY, 0u, 0u }
#define SC_TRANSPORT_WRITE_REPORT_V1_INIT \
    { (uint32_t)sizeof(ScTransportWriteReportV1), SC_TRANSPORT_API_VERSION_V1, 0u, 0u, 0u, 0u, 0u, 0, 0u }
#define SC_TRANSPORT_COMPLETION_V1_INIT \
    { (uint32_t)sizeof(ScTransportCompletionV1), SC_TRANSPORT_API_VERSION_V1, 0u, 0u, 0u, 0u, 0u, 0u, 0u, 0, 0u }
#define SC_TRANSPORT_QUEUE_SNAPSHOT_V1_INIT \
    { (uint32_t)sizeof(ScTransportQueueSnapshotV1), SC_TRANSPORT_API_VERSION_V1, 0u, 0u, 0u, 0u, 0u, 0u, 0u }

uint32_t SC_TRANSPORT_CALL sc_transport_api_version_v1(void);

ScTransportStatusV1 SC_TRANSPORT_CALL sc_transport_cancel_new_v1(
    ScTransportCancelHandleV1 **output);
ScTransportStatusV1 SC_TRANSPORT_CALL sc_transport_cancel_v1(
    ScTransportCancelHandleV1 *handle);
/* Free only after any connect, accept, or cancel call using this handle has returned. */
ScTransportStatusV1 SC_TRANSPORT_CALL sc_transport_cancel_free_v1(
    ScTransportCancelHandleV1 *handle);

/* timeout_ms must be nonzero; a null cancellation handle means timeout-only cancellation. */
ScTransportStatusV1 SC_TRANSPORT_CALL sc_transport_connect_v1(
    const ScTransportEndpointV1 *endpoint,
    const ScTransportStreamOptionsV1 *options,
    uint32_t timeout_ms,
    const ScTransportCancelHandleV1 *cancel,
    ScTransportStreamHandleV1 **output);

ScTransportStatusV1 SC_TRANSPORT_CALL sc_transport_listener_new_v1(
    const ScTransportEndpointV1 *endpoint,
    const ScTransportListenOptionsV1 *options,
    ScTransportListenerHandleV1 **output);
ScTransportStatusV1 SC_TRANSPORT_CALL sc_transport_listener_local_endpoint_v1(
    const ScTransportListenerHandleV1 *handle,
    ScTransportEndpointV1 *output);
/* cancel is required; peer_endpoint may be null. */
ScTransportStatusV1 SC_TRANSPORT_CALL sc_transport_listener_accept_v1(
    const ScTransportListenerHandleV1 *handle,
    const ScTransportCancelHandleV1 *cancel,
    ScTransportEndpointV1 *peer_endpoint,
    ScTransportStreamHandleV1 **output);
/* Free only after any active accept call has returned. */
ScTransportStatusV1 SC_TRANSPORT_CALL sc_transport_listener_free_v1(
    ScTransportListenerHandleV1 *handle);

ScTransportStatusV1 SC_TRANSPORT_CALL sc_transport_stream_read_v1(
    const ScTransportStreamHandleV1 *handle,
    uint8_t *buffer,
    size_t capacity,
    size_t *bytes_read);
/* Success reports local socket-write completion, not remote receipt. */
ScTransportStatusV1 SC_TRANSPORT_CALL sc_transport_stream_write_all_v1(
    const ScTransportStreamHandleV1 *handle,
    const uint8_t *buffer,
    size_t length,
    ScTransportWriteReportV1 *output);
ScTransportStatusV1 SC_TRANSPORT_CALL sc_transport_stream_shutdown_v1(
    const ScTransportStreamHandleV1 *handle);
ScTransportStatusV1 SC_TRANSPORT_CALL sc_transport_stream_set_blocking_v1(
    const ScTransportStreamHandleV1 *handle,
    uint32_t blocking);
ScTransportStatusV1 SC_TRANSPORT_CALL sc_transport_stream_set_nodelay_v1(
    const ScTransportStreamHandleV1 *handle,
    uint32_t nodelay);
/* Shutdown happens before release. Do not race any API call using the same handle. */
ScTransportStatusV1 SC_TRANSPORT_CALL sc_transport_stream_free_v1(
    ScTransportStreamHandleV1 *handle);

ScTransportStatusV1 SC_TRANSPORT_CALL sc_transport_writer_new_v1(
    const ScTransportStreamHandleV1 *stream,
    size_t max_items,
    size_t max_bytes,
    ScTransportWriterHandleV1 **output);
/* Copies into bounded Rust ownership. A rejected buffer was not accepted. */
ScTransportStatusV1 SC_TRANSPORT_CALL sc_transport_writer_submit_v1(
    const ScTransportWriterHandleV1 *handle,
    uint64_t token,
    const uint8_t *buffer,
    size_t length);
/* timeout_ms=0 polls; UINT32_MAX waits indefinitely; EMPTY means no completion is ready. */
ScTransportStatusV1 SC_TRANSPORT_CALL sc_transport_writer_poll_v1(
    const ScTransportWriterHandleV1 *handle,
    uint32_t timeout_ms,
    ScTransportCompletionV1 *output);
ScTransportStatusV1 SC_TRANSPORT_CALL sc_transport_writer_snapshot_v1(
    const ScTransportWriterHandleV1 *handle,
    ScTransportQueueSnapshotV1 *output);
/* Shutdown cancels queued writes and shuts down the shared TCP connection. */
ScTransportStatusV1 SC_TRANSPORT_CALL sc_transport_writer_shutdown_v1(
    const ScTransportWriterHandleV1 *handle);
/* Free only after any active writer API call has returned. */
ScTransportStatusV1 SC_TRANSPORT_CALL sc_transport_writer_free_v1(
    ScTransportWriterHandleV1 *handle);

#ifdef __cplusplus
}
#endif

#endif
