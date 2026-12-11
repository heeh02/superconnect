#include "superconnect_transport.h"

#include <stdio.h>

_Static_assert(sizeof(ScTransportEndpointV1) == 36, "endpoint ABI size");
_Static_assert(sizeof(ScTransportStreamOptionsV1) == 20, "stream options ABI size");
_Static_assert(sizeof(ScTransportListenOptionsV1) == 32, "listen options ABI size");
_Static_assert(sizeof(ScTransportWriteReportV1) == 48, "write report ABI size");
_Static_assert(sizeof(ScTransportCompletionV1) == 64, "completion ABI size");
_Static_assert(sizeof(ScTransportQueueSnapshotV1) == 64, "snapshot ABI size");

int main(void) {
    if (sc_transport_api_version_v1() != SC_TRANSPORT_API_VERSION_V1) return 1;

    ScTransportEndpointV1 endpoint = SC_TRANSPORT_ENDPOINT_V1_INIT;
    ScTransportListenOptionsV1 options = SC_TRANSPORT_LISTEN_OPTIONS_V1_INIT;
    ScTransportEndpointV1 local = SC_TRANSPORT_ENDPOINT_V1_INIT;
    ScTransportStreamOptionsV1 stream_options = SC_TRANSPORT_STREAM_OPTIONS_V1_INIT;
    ScTransportWriteReportV1 report = SC_TRANSPORT_WRITE_REPORT_V1_INIT;
    ScTransportCompletionV1 completion = SC_TRANSPORT_COMPLETION_V1_INIT;
    ScTransportQueueSnapshotV1 snapshot = SC_TRANSPORT_QUEUE_SNAPSHOT_V1_INIT;
    ScTransportListenerHandleV1 *listener = NULL;
    ScTransportCancelHandleV1 *cancel = NULL;
    ScTransportStreamHandleV1 *stream = NULL;
    ScTransportWriterHandleV1 *writer = NULL;
    size_t bytes_read = 0;

    endpoint.family = SC_TRANSPORT_FAMILY_IPV4;
    endpoint.address[0] = 127;
    endpoint.address[3] = 1;
    if (sc_transport_listener_new_v1(&endpoint, &options, &listener) != SC_TRANSPORT_OK) return 2;
    if (sc_transport_listener_local_endpoint_v1(listener, &local) != SC_TRANSPORT_OK) return 3;
    if (local.family != SC_TRANSPORT_FAMILY_IPV4 || local.port == 0) return 4;
    if (sc_transport_cancel_new_v1(&cancel) != SC_TRANSPORT_OK) return 5;
    if (sc_transport_cancel_v1(cancel) != SC_TRANSPORT_OK) return 6;

    if (sc_transport_connect_v1(NULL, NULL, 0, NULL, &stream) != SC_TRANSPORT_INVALID_ARGUMENT) return 7;
    if (sc_transport_listener_accept_v1(listener, NULL, NULL, &stream) != SC_TRANSPORT_INVALID_ARGUMENT) return 8;
    if (sc_transport_stream_read_v1(NULL, NULL, 0, &bytes_read) != SC_TRANSPORT_INVALID_ARGUMENT) return 9;
    if (sc_transport_stream_write_all_v1(NULL, NULL, 0, &report) != SC_TRANSPORT_INVALID_ARGUMENT) return 10;
    if (sc_transport_stream_shutdown_v1(NULL) != SC_TRANSPORT_INVALID_ARGUMENT) return 11;
    if (sc_transport_stream_set_blocking_v1(NULL, 1) != SC_TRANSPORT_INVALID_ARGUMENT) return 12;
    if (sc_transport_stream_set_nodelay_v1(NULL, 1) != SC_TRANSPORT_INVALID_ARGUMENT) return 13;
    if (sc_transport_stream_free_v1(NULL) != SC_TRANSPORT_OK) return 14;

    if (sc_transport_writer_new_v1(NULL, 1, 1, &writer) != SC_TRANSPORT_INVALID_ARGUMENT) return 15;
    if (sc_transport_writer_submit_v1(NULL, 1, NULL, 0) != SC_TRANSPORT_INVALID_ARGUMENT) return 16;
    if (sc_transport_writer_poll_v1(NULL, 0, &completion) != SC_TRANSPORT_INVALID_ARGUMENT) return 17;
    if (sc_transport_writer_snapshot_v1(NULL, &snapshot) != SC_TRANSPORT_INVALID_ARGUMENT) return 18;
    if (sc_transport_writer_shutdown_v1(NULL) != SC_TRANSPORT_INVALID_ARGUMENT) return 19;
    if (sc_transport_writer_free_v1(NULL) != SC_TRANSPORT_OK) return 20;
    if (sc_transport_cancel_free_v1(cancel) != SC_TRANSPORT_OK) return 21;
    if (sc_transport_listener_free_v1(listener) != SC_TRANSPORT_OK) return 22;
    (void)stream_options;
    puts("C transport ABI smoke passed");
    return 0;
}
