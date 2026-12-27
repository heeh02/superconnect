#include <algorithm>
#include "superconnect_transport.h"

#include <atomic>
#include <chrono>
#include <cstdint>
#include <cstdio>
#include <memory>
#include <thread>
#include <type_traits>
#include <vector>

static_assert(sizeof(ScTransportEndpointV1) == 36, "endpoint ABI size");
static_assert(sizeof(ScTransportWriteReportV1) == 48, "write report ABI size");
static_assert(sizeof(ScTransportCompletionV1) == 64, "completion ABI size");
static_assert(std::is_standard_layout<ScTransportEndpointV1>::value, "C layout endpoint");
static_assert(std::is_standard_layout<ScTransportCompletionV1>::value, "C layout completion");

struct Handles {
    ScTransportListenerHandleV1 *listener{};
    ScTransportCancelHandleV1 *cancel{};
    ScTransportStreamHandleV1 *client{};
    ScTransportStreamHandleV1 *accepted{};
    ScTransportWriterHandleV1 *writer{};

    bool cleanup() {
        bool ok = true;
        if (writer) {
            ok = sc_transport_writer_free_v1(writer) == SC_TRANSPORT_OK && ok;
            writer = nullptr;
        }
        if (client) {
            ok = sc_transport_stream_free_v1(client) == SC_TRANSPORT_OK && ok;
            client = nullptr;
        }
        if (accepted) {
            ok = sc_transport_stream_free_v1(accepted) == SC_TRANSPORT_OK && ok;
            accepted = nullptr;
        }
        if (cancel) {
            ok = sc_transport_cancel_free_v1(cancel) == SC_TRANSPORT_OK && ok;
            cancel = nullptr;
        }
        if (listener) {
            ok = sc_transport_listener_free_v1(listener) == SC_TRANSPORT_OK && ok;
            listener = nullptr;
        }
        return ok;
    }

    ~Handles() {
        cleanup();
    }
};

struct AcceptResult {
    ScTransportStatusV1 status{SC_TRANSPORT_INTERNAL_PANIC};
    ScTransportEndpointV1 peer = SC_TRANSPORT_ENDPOINT_V1_INIT;
    ScTransportStreamHandleV1 *stream{};
};

struct BlockedRead {
    std::atomic<bool> started{false};
    std::atomic<bool> done{false};
    ScTransportStatusV1 status{SC_TRANSPORT_INTERNAL_PANIC};
    size_t bytes_read{};
};

static bool read_exact(ScTransportStreamHandleV1 *stream, std::vector<uint8_t> &bytes) {
    size_t offset = 0;
    while (offset < bytes.size()) {
        size_t count = 0;
        const size_t requested = std::min<size_t>(bytes.size() - offset, 257);
        const auto status = sc_transport_stream_read_v1(
            stream, bytes.data() + offset, requested, &count);
        if (status != SC_TRANSPORT_OK || count == 0) return false;
        offset += count;
    }
    return true;
}

static int fail(const char *stage) {
    std::fprintf(stderr, "C++ transport ABI roundtrip failed at %s\n", stage);
    return 1;
}

static int run_roundtrip() {
    Handles handles;
    ScTransportEndpointV1 endpoint = SC_TRANSPORT_ENDPOINT_V1_INIT;
    ScTransportEndpointV1 local = SC_TRANSPORT_ENDPOINT_V1_INIT;
    ScTransportListenOptionsV1 listen_options = SC_TRANSPORT_LISTEN_OPTIONS_V1_INIT;
    ScTransportStreamOptionsV1 stream_options = SC_TRANSPORT_STREAM_OPTIONS_V1_INIT;

    endpoint.family = SC_TRANSPORT_FAMILY_IPV4;
    endpoint.address[0] = 127;
    endpoint.address[3] = 1;
    if (sc_transport_listener_new_v1(&endpoint, &listen_options, &handles.listener) != SC_TRANSPORT_OK)
        return fail("listener create");
    if (sc_transport_listener_local_endpoint_v1(handles.listener, &local) != SC_TRANSPORT_OK
        || local.family != SC_TRANSPORT_FAMILY_IPV4 || local.port == 0)
        return fail("ephemeral listener endpoint");
    if (sc_transport_cancel_new_v1(&handles.cancel) != SC_TRANSPORT_OK)
        return fail("cancel handle create");

    AcceptResult accepted;
    std::thread accept_thread([&] {
        accepted.status = sc_transport_listener_accept_v1(
            handles.listener, handles.cancel, &accepted.peer, &accepted.stream);
    });

    const auto connect_status = sc_transport_connect_v1(
        &local, &stream_options, 2000, nullptr, &handles.client);
    if (connect_status != SC_TRANSPORT_OK) {
        sc_transport_cancel_v1(handles.cancel);
        accept_thread.join();
        if (accepted.stream) handles.accepted = accepted.stream;
        return fail("client connect");
    }
    accept_thread.join();
    handles.accepted = accepted.stream;
    if (accepted.status != SC_TRANSPORT_OK || !handles.accepted
        || accepted.peer.family != SC_TRANSPORT_FAMILY_IPV4)
        return fail("listener accept");

    std::vector<uint8_t> client_bytes(32771);
    for (size_t i = 0; i < client_bytes.size(); ++i)
        client_bytes[i] = static_cast<uint8_t>((i * 37u + 11u) & 0xffu);
    ScTransportWriteReportV1 report = SC_TRANSPORT_WRITE_REPORT_V1_INIT;
    if (sc_transport_stream_write_all_v1(
            handles.client, client_bytes.data(), client_bytes.size(), &report) != SC_TRANSPORT_OK
        || report.bytes_accepted != client_bytes.size()
        || report.bytes_written != client_bytes.size())
        return fail("client write");
    std::vector<uint8_t> received_client(client_bytes.size());
    if (!read_exact(handles.accepted, received_client) || received_client != client_bytes)
        return fail("partial-safe client read");

    std::vector<uint8_t> server_bytes(8197);
    for (size_t i = 0; i < server_bytes.size(); ++i)
        server_bytes[i] = static_cast<uint8_t>((i * 19u + 3u) & 0xffu);
    report = SC_TRANSPORT_WRITE_REPORT_V1_INIT;
    if (sc_transport_stream_write_all_v1(
            handles.accepted, server_bytes.data(), server_bytes.size(), &report) != SC_TRANSPORT_OK
        || report.bytes_written != server_bytes.size())
        return fail("server write");
    std::vector<uint8_t> received_server(server_bytes.size());
    if (!read_exact(handles.client, received_server) || received_server != server_bytes)
        return fail("partial-safe server read");

    if (sc_transport_writer_new_v1(handles.client, 4, 32768, &handles.writer) != SC_TRANSPORT_OK)
        return fail("bounded writer create");
    std::vector<uint8_t> first(3001);
    std::vector<uint8_t> second(4203);
    for (size_t i = 0; i < first.size(); ++i)
        first[i] = static_cast<uint8_t>((i * 7u + 0x31u) & 0xffu);
    for (size_t i = 0; i < second.size(); ++i)
        second[i] = static_cast<uint8_t>((i * 13u + 0x72u) & 0xffu);
    if (sc_transport_writer_submit_v1(handles.writer, 0xabc001u, first.data(), first.size()) != SC_TRANSPORT_OK
        || sc_transport_writer_submit_v1(handles.writer, 0xabc002u, second.data(), second.size()) != SC_TRANSPORT_OK)
        return fail("bounded writer submit");

    // Local completion alone cannot free a credit. The test never depends on how
    // quickly the kernel accepts the writes or when the worker runs.
    if (sc_transport_writer_submit_v1(handles.writer, 0xabc001u, first.data(), first.size())
            != SC_TRANSPORT_DUPLICATE_TOKEN
        || sc_transport_writer_submit_v1(handles.writer, 0xabc003u, client_bytes.data(), 32768)
            != SC_TRANSPORT_QUEUE_FULL
        || sc_transport_writer_submit_v1(handles.writer, 0xabc004u, client_bytes.data(), client_bytes.size())
            != SC_TRANSPORT_TOO_LARGE)
        return fail("bounded writer rejection");
    ScTransportQueueSnapshotV1 snapshot = SC_TRANSPORT_QUEUE_SNAPSHOT_V1_INIT;
    if (sc_transport_writer_snapshot_v1(handles.writer, &snapshot) != SC_TRANSPORT_OK
        || snapshot.outstanding_items != 2
        || snapshot.outstanding_bytes != first.size() + second.size())
        return fail("rejection changed queue credits");

    ScTransportCompletionV1 completion = SC_TRANSPORT_COMPLETION_V1_INIT;
    if (sc_transport_writer_poll_v1(handles.writer, 2000, &completion) != SC_TRANSPORT_OK
        || completion.token != 0xabc001u
        || completion.status != SC_TRANSPORT_COMPLETION_WRITTEN
        || completion.bytes_accepted != first.size()
        || completion.bytes_written != first.size())
        return fail("first token completion");
    completion = SC_TRANSPORT_COMPLETION_V1_INIT;
    if (sc_transport_writer_poll_v1(handles.writer, 2000, &completion) != SC_TRANSPORT_OK
        || completion.token != 0xabc002u
        || completion.status != SC_TRANSPORT_COMPLETION_WRITTEN
        || completion.bytes_accepted != second.size()
        || completion.bytes_written != second.size())
        return fail("second token completion");
    completion = SC_TRANSPORT_COMPLETION_V1_INIT;
    if (sc_transport_writer_poll_v1(handles.writer, 0, &completion) != SC_TRANSPORT_EMPTY)
        return fail("exactly-once completion drain");

    std::vector<uint8_t> queued_expected;
    queued_expected.reserve(first.size() + second.size());
    queued_expected.insert(queued_expected.end(), first.begin(), first.end());
    queued_expected.insert(queued_expected.end(), second.begin(), second.end());
    std::vector<uint8_t> queued_received(queued_expected.size());
    if (!read_exact(handles.accepted, queued_received) || queued_received != queued_expected)
        return fail("queued write byte order");

    auto blocked_read = std::make_shared<BlockedRead>();
    std::thread reader([blocked_read, stream = handles.client] {
        uint8_t byte = 0;
        blocked_read->started.store(true, std::memory_order_release);
        blocked_read->status = sc_transport_stream_read_v1(stream, &byte, 1, &blocked_read->bytes_read);
        blocked_read->done.store(true, std::memory_order_release);
    });
    while (!blocked_read->started.load(std::memory_order_acquire))
        std::this_thread::yield();
    std::this_thread::sleep_for(std::chrono::milliseconds(30));
    const auto shutdown_status = sc_transport_stream_shutdown_v1(handles.client);
    const auto deadline = std::chrono::steady_clock::now() + std::chrono::seconds(2);
    while (!blocked_read->done.load(std::memory_order_acquire)
        && std::chrono::steady_clock::now() < deadline)
        std::this_thread::sleep_for(std::chrono::milliseconds(1));
    if (!blocked_read->done.load(std::memory_order_acquire)) {
        reader.detach();
        handles.client = nullptr; // Keep the opaque handle alive for the detached failure path.
        return fail("shutdown waking blocked read");
    }
    reader.join();
    if (shutdown_status != SC_TRANSPORT_OK) return fail("stream shutdown");
    if (blocked_read->status != SC_TRANSPORT_OK
        && blocked_read->status != SC_TRANSPORT_IO_ERROR
        && blocked_read->status != SC_TRANSPORT_CLOSED)
        return fail("blocked read terminal status");

    if (sc_transport_writer_shutdown_v1(handles.writer) != SC_TRANSPORT_OK
        || sc_transport_writer_submit_v1(handles.writer, 0xabc005u, first.data(), first.size())
            != SC_TRANSPORT_CLOSED)
        return fail("terminal writer admission");
    if (!handles.cleanup()) return fail("handle cleanup");
    std::puts("C++ transport ABI roundtrip passed");
    return 0;
}

int main() {
    if (sc_transport_api_version_v1() != SC_TRANSPORT_API_VERSION_V1)
        return fail("API version");
    return run_roundtrip();
}
