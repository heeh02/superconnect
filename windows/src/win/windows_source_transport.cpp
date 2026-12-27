#include "win/windows_source_transport.hpp"

#ifdef _WIN32

#include <winsock2.h>
#include "win/windows_transport_endpoint.hpp"

#include <algorithm>
#include <array>
#include <atomic>
#include <chrono>
#include <cstddef>
#include <mutex>
#include <thread>
#include <utility>
#include <vector>

namespace superconnect {
namespace {

constexpr std::size_t kMaximumHostBytes = 255;
constexpr std::size_t kMaximumQueuedBytes = 1U << 20;
constexpr std::size_t kMaximumQueuedWrites = 64;
constexpr std::uint32_t kConnectTimeoutMs = 10'000;
constexpr std::uint32_t kReadTimeoutMs = 1'000;
constexpr std::uint32_t kWriterPollMs = 100;

}  // namespace

bool WindowsSourceEndpoint::valid() const noexcept {
    return !host.empty() && host.size() <= kMaximumHostBytes && port != 0
        && std::all_of(host.begin(), host.end(), [](unsigned char value) {
               return value >= 0x21 && value <= 0x7e;
           });
}

struct WindowsSourceTransport::Impl {
    mutable std::mutex stateMutex;
    std::atomic<bool> running{false};
    bool connected = false;
    bool closedReported = false;
    bool wsaStarted = false;
    WindowsSourceEndpoint endpoint;
    WindowsSourceTransportIdentity identity;
    WindowsSourceTransportCallbacks callbacks;
    ScTransportCancelHandleV1* connectCancel = nullptr;
    ScTransportStreamHandleV1* stream = nullptr;
    ScTransportWriterHandleV1* writer = nullptr;
    std::jthread connectorThread;
    std::jthread readerThread;
    std::jthread completionThread;

    ~Impl() { stop_and_drain(); }

    bool is_running() const noexcept { return running.load(); }

    bool is_connected() const noexcept {
        std::scoped_lock lock(stateMutex);
        return connected;
    }

    void notify_connected() noexcept {
        WindowsSourceTransportCallbacks current;
        WindowsSourceTransportIdentity currentIdentity;
        {
            std::scoped_lock lock(stateMutex);
            if (!running || connected || stream == nullptr || writer == nullptr) return;
            connected = true;
            current = callbacks;
            currentIdentity = identity;
        }
        try {
            if (current.onConnected) current.onConnected(currentIdentity);
        } catch (...) {
            close_once();
        }
    }

    void notify_write(std::uint64_t operation, bool success) noexcept {
        WindowsSourceTransportCallbacks current;
        WindowsSourceTransportIdentity currentIdentity;
        {
            std::scoped_lock lock(stateMutex);
            current = callbacks;
            currentIdentity = identity;
        }
        try {
            if (current.onWriteCompleted) {
                current.onWriteCompleted(currentIdentity, operation, success);
            }
        } catch (...) {
            close_once();
        }
    }

    void notify_bytes(std::vector<std::uint8_t> bytes) noexcept {
        WindowsSourceTransportCallbacks current;
        WindowsSourceTransportIdentity currentIdentity;
        {
            std::scoped_lock lock(stateMutex);
            if (!running || !connected) {
                std::fill(bytes.begin(), bytes.end(), std::uint8_t{0});
                return;
            }
            current = callbacks;
            currentIdentity = identity;
        }
        try {
            if (current.onBytes) current.onBytes(currentIdentity, std::move(bytes));
        } catch (...) {
            std::fill(bytes.begin(), bytes.end(), std::uint8_t{0});
            close_once();
        }
    }

    void close_once() noexcept {
        WindowsSourceTransportCallbacks current;
        WindowsSourceTransportIdentity currentIdentity;
        ScTransportWriterHandleV1* currentWriter = nullptr;
        ScTransportStreamHandleV1* currentStream = nullptr;
        bool notify = false;
        {
            std::scoped_lock lock(stateMutex);
            if (!closedReported) {
                closedReported = true;
                notify = true;
            }
            running = false;
            connected = false;
            current = callbacks;
            currentIdentity = identity;
            currentWriter = writer;
            currentStream = stream;
        }
        if (currentWriter != nullptr) {
            static_cast<void>(sc_transport_writer_shutdown_v1(currentWriter));
        } else if (currentStream != nullptr) {
            static_cast<void>(sc_transport_stream_shutdown_v1(currentStream));
        }
        if (notify && current.onClosed) {
            try {
                current.onClosed(currentIdentity);
            } catch (...) {
            }
        }
    }

    void connect_loop(std::stop_token token) {
        WindowsSourceEndpoint requested;
        ScTransportCancelHandleV1* cancel = nullptr;
        {
            std::scoped_lock lock(stateMutex);
            if (!running) return;
            requested = endpoint;
            cancel = connectCancel;
        }

        const auto deadline = std::chrono::steady_clock::now()
            + std::chrono::milliseconds(kConnectTimeoutMs);
        const auto endpoints = windows_resolve_transport_endpoints(
            requested.host, requested.port, token, deadline);
        if (endpoints.empty()) {
            if (is_running()) close_once();
            return;
        }

        ScTransportStreamHandleV1* connectedStream = nullptr;
        for (const auto& numeric : endpoints) {
            if (!is_running() || token.stop_requested()) break;
            const auto now = std::chrono::steady_clock::now();
            if (now >= deadline) break;
            auto remaining = std::chrono::duration_cast<std::chrono::milliseconds>(
                deadline - now).count();
            const auto timeout = static_cast<std::uint32_t>(
                std::clamp<std::int64_t>(remaining, 1, kConnectTimeoutMs));
            ScTransportStreamOptionsV1 options = SC_TRANSPORT_STREAM_OPTIONS_V1_INIT;
            options.flags = SC_TRANSPORT_STREAM_BLOCKING | SC_TRANSPORT_STREAM_NODELAY;
            options.read_timeout_ms = kReadTimeoutMs;
            ScTransportStreamHandleV1* candidate = nullptr;
            const auto status = sc_transport_connect_v1(
                &numeric, &options, timeout, cancel, &candidate);
            if (status == SC_TRANSPORT_OK && candidate != nullptr) {
                connectedStream = candidate;
                break;
            }
            if (status == SC_TRANSPORT_CANCELLED || token.stop_requested()
                || !is_running()) {
                break;
            }
        }
        if (connectedStream == nullptr) {
            if (is_running()) close_once();
            return;
        }

        ScTransportWriterHandleV1* connectedWriter = nullptr;
        const auto writerStatus = sc_transport_writer_new_v1(
            connectedStream,
            kMaximumQueuedWrites,
            kMaximumQueuedBytes,
            &connectedWriter);
        if (writerStatus != SC_TRANSPORT_OK || connectedWriter == nullptr) {
            static_cast<void>(sc_transport_stream_free_v1(connectedStream));
            if (is_running()) close_once();
            return;
        }

        bool published = false;
        {
            std::scoped_lock lock(stateMutex);
            if (running) {
                stream = connectedStream;
                writer = connectedWriter;
                published = true;
            }
        }
        if (!published) {
            static_cast<void>(sc_transport_writer_shutdown_v1(connectedWriter));
            static_cast<void>(sc_transport_writer_free_v1(connectedWriter));
            static_cast<void>(sc_transport_stream_free_v1(connectedStream));
            return;
        }

        notify_connected();
        if (!is_running()) return;
        try {
            readerThread = std::jthread(
                [this, connectedStream](std::stop_token readerToken) {
                    reader_loop(readerToken, connectedStream);
                });
            completionThread = std::jthread(
                [this, connectedWriter](std::stop_token writerToken) {
                    completion_loop(writerToken, connectedWriter);
                });
        } catch (...) {
            close_once();
        }
    }

    void reader_loop(
        std::stop_token token,
        ScTransportStreamHandleV1* currentStream
    ) {
        std::array<std::uint8_t, 64 * 1024> buffer{};
        while (!token.stop_requested() && is_running()) {
            std::size_t bytesRead = 0;
            const auto status = sc_transport_stream_read_v1(
                currentStream, buffer.data(), buffer.size(), &bytesRead);
            if (status == SC_TRANSPORT_OK) {
                if (bytesRead == 0) break;
                std::vector<std::uint8_t> bytes(
                    buffer.begin(), buffer.begin() + static_cast<std::ptrdiff_t>(bytesRead));
                std::fill(buffer.begin(),
                          buffer.begin() + static_cast<std::ptrdiff_t>(bytesRead),
                          std::uint8_t{0});
                notify_bytes(std::move(bytes));
                continue;
            }
            if (status == SC_TRANSPORT_TIMEOUT || status == SC_TRANSPORT_WOULD_BLOCK) {
                continue;
            }
            break;
        }
        std::fill(buffer.begin(), buffer.end(), std::uint8_t{0});
        if (is_running()) close_once();
    }

    void completion_loop(
        std::stop_token token,
        ScTransportWriterHandleV1* currentWriter
    ) {
        while (!token.stop_requested()) {
            ScTransportCompletionV1 completion = SC_TRANSPORT_COMPLETION_V1_INIT;
            const auto status = sc_transport_writer_poll_v1(
                currentWriter, kWriterPollMs, &completion);
            if (status == SC_TRANSPORT_OK) {
                const bool written = completion.status == SC_TRANSPORT_COMPLETION_WRITTEN
                    && completion.bytes_written == completion.bytes_accepted;
                notify_write(completion.token, written);
                if (!written && is_running()) close_once();
                continue;
            }
            if (status == SC_TRANSPORT_EMPTY) {
                if (!is_running()) {
                    ScTransportQueueSnapshotV1 snapshot = SC_TRANSPORT_QUEUE_SNAPSHOT_V1_INIT;
                    if (sc_transport_writer_snapshot_v1(currentWriter, &snapshot)
                            == SC_TRANSPORT_OK
                        && snapshot.outstanding_items == 0) {
                        return;
                    }
                }
                continue;
            }
            if (is_running()) close_once();
            return;
        }
    }

    bool start(
        const WindowsSourceEndpoint& requestedEndpoint,
        WindowsSourceTransportIdentity requestedIdentity,
        WindowsSourceTransportCallbacks requestedCallbacks
    ) {
        if (!requestedEndpoint.valid() || requestedIdentity.generation == 0
            || requestedIdentity.attempt == 0 || requestedIdentity.operation == 0
            || !requestedCallbacks.onConnected || !requestedCallbacks.onClosed
            || sc_transport_api_version_v1() != SC_TRANSPORT_API_VERSION_V1) {
            return false;
        }
        {
            std::scoped_lock lock(stateMutex);
            if (running || connectorThread.joinable() || readerThread.joinable()
                || completionThread.joinable()) {
                return false;
            }
            endpoint = requestedEndpoint;
            identity = requestedIdentity;
            callbacks = std::move(requestedCallbacks);
            connected = false;
            closedReported = false;
        }

        WSADATA data{};
        if (WSAStartup(MAKEWORD(2, 2), &data) != 0) return false;
        wsaStarted = true;
        ScTransportCancelHandleV1* cancel = nullptr;
        if (sc_transport_cancel_new_v1(&cancel) != SC_TRANSPORT_OK || cancel == nullptr) {
            WSACleanup();
            wsaStarted = false;
            return false;
        }
        {
            std::scoped_lock lock(stateMutex);
            connectCancel = cancel;
            running = true;
        }
        try {
            connectorThread = std::jthread(
                [this](std::stop_token token) {
                    try {
                        connect_loop(token);
                    } catch (...) {
                        if (is_running()) close_once();
                    }
                });
        } catch (...) {
            std::scoped_lock lock(stateMutex);
            running = false;
            connectCancel = nullptr;
            static_cast<void>(sc_transport_cancel_free_v1(cancel));
            WSACleanup();
            wsaStarted = false;
            callbacks = {};
            endpoint = {};
            identity = {};
            return false;
        }
        return true;
    }

    bool enqueue(
        WindowsSourceTransportIdentity requestedIdentity,
        std::uint64_t writeOperation,
        std::vector<std::uint8_t> bytes
    ) {
        if (writeOperation == 0 || bytes.empty() || bytes.size() > kMaximumQueuedBytes) {
            std::fill(bytes.begin(), bytes.end(), std::uint8_t{0});
            return false;
        }
        ScTransportStatusV1 status = SC_TRANSPORT_INVALID_ARGUMENT;
        {
            // Stop/free waits on this owner lock so submit cannot outlive its writer handle.
            std::scoped_lock lock(stateMutex);
            if (running && connected && identity == requestedIdentity && writer != nullptr) {
                status = sc_transport_writer_submit_v1(
                    writer, writeOperation, bytes.data(), bytes.size());
            }
        }
        std::fill(bytes.begin(), bytes.end(), std::uint8_t{0});
        return status == SC_TRANSPORT_OK;
    }

    void stop_and_drain() noexcept {
        ScTransportCancelHandleV1* cancel = nullptr;
        {
            std::scoped_lock lock(stateMutex);
            running = false;
            connected = false;
            cancel = connectCancel;
        }
        connectorThread.request_stop();
        if (cancel != nullptr) static_cast<void>(sc_transport_cancel_v1(cancel));
        if (connectorThread.joinable()) connectorThread.join();

        ScTransportWriterHandleV1* currentWriter = nullptr;
        ScTransportStreamHandleV1* currentStream = nullptr;
        {
            std::scoped_lock lock(stateMutex);
            currentWriter = writer;
            currentStream = stream;
        }
        if (currentWriter != nullptr) {
            static_cast<void>(sc_transport_writer_shutdown_v1(currentWriter));
        }
        if (currentStream != nullptr) {
            static_cast<void>(sc_transport_stream_shutdown_v1(currentStream));
        }
        readerThread.request_stop();
        if (readerThread.joinable()) readerThread.join();
        if (completionThread.joinable()) completionThread.join();
        if (currentWriter != nullptr) {
            static_cast<void>(sc_transport_writer_free_v1(currentWriter));
        }
        if (currentStream != nullptr) {
            static_cast<void>(sc_transport_stream_free_v1(currentStream));
        }
        if (cancel != nullptr) static_cast<void>(sc_transport_cancel_free_v1(cancel));

        {
            std::scoped_lock lock(stateMutex);
            connectCancel = nullptr;
            writer = nullptr;
            stream = nullptr;
            callbacks = {};
            endpoint = {};
            identity = {};
            connected = false;
            closedReported = false;
        }
        if (wsaStarted) {
            WSACleanup();
            wsaStarted = false;
        }
    }
};

WindowsSourceTransport::WindowsSourceTransport() : impl_(std::make_unique<Impl>()) {}

WindowsSourceTransport::~WindowsSourceTransport() = default;

bool WindowsSourceTransport::start(
    const WindowsSourceEndpoint& endpoint,
    WindowsSourceTransportIdentity identity,
    WindowsSourceTransportCallbacks callbacks
) {
    return impl_->start(endpoint, identity, std::move(callbacks));
}

bool WindowsSourceTransport::enqueue(
    WindowsSourceTransportIdentity identity,
    std::uint64_t writeOperation,
    std::vector<std::uint8_t> bytes
) {
    return impl_->enqueue(identity, writeOperation, std::move(bytes));
}

void WindowsSourceTransport::stop_and_drain() noexcept { impl_->stop_and_drain(); }

bool WindowsSourceTransport::running() const noexcept { return impl_->is_running(); }

bool WindowsSourceTransport::connected() const noexcept { return impl_->is_connected(); }

}  // namespace superconnect

#endif
