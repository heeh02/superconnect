#include "win/windows_source_transport.hpp"
#include "superconnect_transport.h"

#ifdef _WIN32

#include <algorithm>
#include <array>
#include <chrono>
#include <condition_variable>
#include <cstddef>
#include <cstdint>
#include <iostream>
#include <memory>
#include <mutex>
#include <stdexcept>
#include <string>
#include <thread>
#include <utility>
#include <vector>

namespace {

using namespace std::chrono_literals;
using superconnect::WindowsSourceEndpoint;
using superconnect::WindowsSourceTransport;
using superconnect::WindowsSourceTransportCallbacks;
using superconnect::WindowsSourceTransportIdentity;

void require(bool condition, const char* message) {
    if (!condition) throw std::runtime_error(message);
}

enum class EventKind { connected, bytes, writeCompleted, closed };

struct Event final {
    EventKind kind = EventKind::closed;
    WindowsSourceTransportIdentity identity{};
    std::uint64_t operation = 0;
    bool success = false;
    std::vector<std::uint8_t> bytes;
};

class EventMonitor final {
public:
    WindowsSourceTransportCallbacks callbacks() {
        return {
            .onConnected = [this](WindowsSourceTransportIdentity identity) {
                record({EventKind::connected, identity});
            },
            .onBytes = [this](
                WindowsSourceTransportIdentity identity,
                std::vector<std::uint8_t> bytes
            ) {
                record({EventKind::bytes, identity, 0, false, std::move(bytes)});
            },
            .onWriteCompleted = [this](
                WindowsSourceTransportIdentity identity,
                std::uint64_t operation,
                bool success
            ) {
                record({EventKind::writeCompleted, identity, operation, success});
            },
            .onClosed = [this](WindowsSourceTransportIdentity identity) {
                record({EventKind::closed, identity});
            },
        };
    }

    template <typename Predicate>
    bool wait_for(Predicate predicate, std::chrono::milliseconds timeout = 5s) {
        std::unique_lock lock(mutex_);
        return changed_.wait_for(lock, timeout, [&] {
            return std::any_of(events_.begin(), events_.end(), predicate);
        });
    }

    bool wait_for_payload(
        WindowsSourceTransportIdentity identity,
        const std::vector<std::uint8_t>& expected,
        std::chrono::milliseconds timeout = 5s
    ) {
        std::unique_lock lock(mutex_);
        const bool received = changed_.wait_for(lock, timeout, [&] {
            std::size_t total = 0;
            for (const auto& event : events_) {
                if (event.kind == EventKind::bytes && event.identity == identity) {
                    total += event.bytes.size();
                }
            }
            return total >= expected.size();
        });
        if (!received) return false;
        std::vector<std::uint8_t> aggregate;
        for (const auto& event : events_) {
            if (event.kind == EventKind::bytes && event.identity == identity) {
                aggregate.insert(aggregate.end(), event.bytes.begin(), event.bytes.end());
            }
        }
        return aggregate == expected;
    }

    std::vector<Event> snapshot() const {
        std::scoped_lock lock(mutex_);
        return events_;
    }

private:
    void record(Event event) {
        {
            std::scoped_lock lock(mutex_);
            events_.push_back(std::move(event));
        }
        changed_.notify_all();
    }

    mutable std::mutex mutex_;
    std::condition_variable changed_;
    std::vector<Event> events_;
};

class PeerStream final {
public:
    explicit PeerStream(ScTransportStreamHandleV1* stream) : stream_(stream) {}
    ~PeerStream() {
        if (stream_ != nullptr) {
            static_cast<void>(sc_transport_stream_shutdown_v1(stream_));
            static_cast<void>(sc_transport_stream_free_v1(stream_));
        }
    }

    PeerStream(const PeerStream&) = delete;
    PeerStream& operator=(const PeerStream&) = delete;

    bool write(const std::vector<std::uint8_t>& bytes) const {
        ScTransportWriteReportV1 report = SC_TRANSPORT_WRITE_REPORT_V1_INIT;
        const auto status = sc_transport_stream_write_all_v1(
            stream_, bytes.data(), bytes.size(), &report);
        return status == SC_TRANSPORT_OK && report.status == SC_TRANSPORT_OK
            && report.bytes_accepted == bytes.size()
            && report.bytes_written == bytes.size();
    }

    bool read_exact(const std::vector<std::uint8_t>& expected) const {
        std::vector<std::uint8_t> received(expected.size());
        std::size_t offset = 0;
        const auto deadline = std::chrono::steady_clock::now() + 4s;
        while (offset < received.size() && std::chrono::steady_clock::now() < deadline) {
            std::size_t count = 0;
            const auto status = sc_transport_stream_read_v1(
                stream_, received.data() + offset, received.size() - offset, &count);
            if (status == SC_TRANSPORT_TIMEOUT || status == SC_TRANSPORT_WOULD_BLOCK) continue;
            if (status != SC_TRANSPORT_OK || count == 0) return false;
            offset += count;
        }
        return offset == expected.size() && received == expected;
    }

    void shutdown() const {
        require(sc_transport_stream_shutdown_v1(stream_) == SC_TRANSPORT_OK,
                "peer shuts down its TCP stream");
    }

    bool observes_close(std::chrono::milliseconds timeout) const {
        const auto deadline = std::chrono::steady_clock::now() + timeout;
        std::uint8_t byte = 0;
        while (std::chrono::steady_clock::now() < deadline) {
            std::size_t count = 0;
            const auto status = sc_transport_stream_read_v1(stream_, &byte, 1, &count);
            if (status == SC_TRANSPORT_OK) {
                if (count == 0) return true;
                return false;
            }
            if (status == SC_TRANSPORT_TIMEOUT || status == SC_TRANSPORT_WOULD_BLOCK) continue;
            return status == SC_TRANSPORT_CLOSED || status == SC_TRANSPORT_IO_ERROR;
        }
        return false;
    }

private:
    ScTransportStreamHandleV1* stream_ = nullptr;
};

class LoopbackPeer final {
public:
    LoopbackPeer() = default;

    void start() {
        require(sc_transport_api_version_v1() == SC_TRANSPORT_API_VERSION_V1,
                "transport ABI version mismatch");
        require(sc_transport_cancel_new_v1(&cancel_) == SC_TRANSPORT_OK && cancel_ != nullptr,
                "peer cancel handle creation");
        ScTransportEndpointV1 bind = SC_TRANSPORT_ENDPOINT_V1_INIT;
        bind.family = SC_TRANSPORT_FAMILY_IPV4;
        bind.address[0] = 127;
        bind.address[3] = 1;
        ScTransportListenOptionsV1 options = SC_TRANSPORT_LISTEN_OPTIONS_V1_INIT;
        options.backlog = 4;
        options.accept_poll_interval_ms = 10;
        options.accepted_stream_flags =
            SC_TRANSPORT_STREAM_BLOCKING | SC_TRANSPORT_STREAM_NODELAY;
        options.read_timeout_ms = 1'000;
        options.write_timeout_ms = 1'000;
        require(sc_transport_listener_new_v1(&bind, &options, &listener_) == SC_TRANSPORT_OK
                    && listener_ != nullptr,
                "peer loopback listener creation");
        local_ = SC_TRANSPORT_ENDPOINT_V1_INIT;
        require(sc_transport_listener_local_endpoint_v1(listener_, &local_) == SC_TRANSPORT_OK
                    && local_.family == SC_TRANSPORT_FAMILY_IPV4 && local_.port != 0,
                "peer numeric endpoint query");
    }

    ~LoopbackPeer() {
        if (listener_ != nullptr) {
            static_cast<void>(sc_transport_listener_free_v1(listener_));
        }
        if (cancel_ != nullptr) {
            static_cast<void>(sc_transport_cancel_free_v1(cancel_));
        }
    }

    LoopbackPeer(const LoopbackPeer&) = delete;
    LoopbackPeer& operator=(const LoopbackPeer&) = delete;

    WindowsSourceEndpoint endpoint() const {
        return {"127.0.0.1", local_.port};
    }

    std::unique_ptr<PeerStream> accept_one() {
        struct Result final {
            std::mutex mutex;
            std::condition_variable changed;
            bool ready = false;
            ScTransportStatusV1 status = SC_TRANSPORT_INTERNAL_PANIC;
            ScTransportStreamHandleV1* stream = nullptr;
        };
        auto result = std::make_shared<Result>();
        std::jthread acceptThread([this, result] {
            ScTransportEndpointV1 remote = SC_TRANSPORT_ENDPOINT_V1_INIT;
            ScTransportStreamHandleV1* accepted = nullptr;
            const auto status = sc_transport_listener_accept_v1(
                listener_, cancel_, &remote, &accepted);
            {
                std::scoped_lock lock(result->mutex);
                result->status = status;
                result->stream = accepted;
                result->ready = true;
            }
            result->changed.notify_all();
        });

        std::unique_lock lock(result->mutex);
        if (!result->changed.wait_for(lock, 6s, [&] { return result->ready; })) {
            lock.unlock();
            static_cast<void>(sc_transport_cancel_v1(cancel_));
            acceptThread.join();
            if (result->stream != nullptr) {
                static_cast<void>(sc_transport_stream_free_v1(result->stream));
                result->stream = nullptr;
            }
            throw std::runtime_error("peer accept timed out");
        }
        const auto status = result->status;
        auto* stream = result->stream;
        lock.unlock();
        acceptThread.join();
        if (status != SC_TRANSPORT_OK || stream == nullptr) {
            if (stream != nullptr) static_cast<void>(sc_transport_stream_free_v1(stream));
            throw std::runtime_error("peer accept failed");
        }
        return std::make_unique<PeerStream>(stream);
    }

private:
    ScTransportListenerHandleV1* listener_ = nullptr;
    ScTransportCancelHandleV1* cancel_ = nullptr;
    ScTransportEndpointV1 local_ = SC_TRANSPORT_ENDPOINT_V1_INIT;
};

std::vector<std::uint8_t> payload(std::uint8_t seed, std::size_t size) {
    std::vector<std::uint8_t> bytes(size);
    for (std::size_t index = 0; index < size; ++index) {
        bytes[index] = static_cast<std::uint8_t>((index * 37U + seed) & 0xffU);
    }
    return bytes;
}

std::unique_ptr<PeerStream> exercise_generation(
    WindowsSourceTransport& transport,
    EventMonitor& monitor,
    LoopbackPeer& peer,
    WindowsSourceTransportIdentity identity,
    std::uint64_t writeOperation,
    std::uint8_t seed
) {
    require(transport.start(peer.endpoint(), identity, monitor.callbacks()),
            "Windows Source transport starts");
    auto accepted = peer.accept_one();
    require(monitor.wait_for([&](const Event& event) {
        return event.kind == EventKind::connected && event.identity == identity;
    }), "Windows Source transport reports connected identity");
    require(transport.connected(), "Windows Source connection remains active");

    const auto peerPayload = payload(seed, 12'347);
    const std::array<std::size_t, 3> fragmentSizes{127, 2'049, 4'093};
    std::size_t offset = 0;
    for (const auto length : fragmentSizes) {
        const std::vector<std::uint8_t> fragment(
            peerPayload.begin() + static_cast<std::ptrdiff_t>(offset),
            peerPayload.begin() + static_cast<std::ptrdiff_t>(offset + length));
        require(accepted->write(fragment), "peer writes a split fixture payload");
        offset += length;
        std::this_thread::sleep_for(5ms);
    }
    const std::vector<std::uint8_t> tail(
        peerPayload.begin() + static_cast<std::ptrdiff_t>(offset), peerPayload.end());
    require(accepted->write(tail), "peer writes the final fixture fragment");
    offset += tail.size();
    require(offset == peerPayload.size(), "peer fixture fragments cover the payload");
    require(monitor.wait_for_payload(identity, peerPayload),
            "Windows Source aggregates arbitrary reader chunks into the exact peer payload");

    const auto sourcePayload = payload(static_cast<std::uint8_t>(seed + 1U), 23'119);
    require(transport.enqueue(identity, writeOperation, sourcePayload),
            "Windows Source bounded writer accepts the control write");
    require(accepted->read_exact(sourcePayload),
            "peer receives exact Source write bytes in order");
    require(monitor.wait_for([&](const Event& event) {
        return event.kind == EventKind::writeCompleted && event.identity == identity
            && event.operation == writeOperation && event.success;
    }), "Windows Source reports exact write-operation completion");
    return accepted;
}

void stop_and_require_idle_read_drain(
    WindowsSourceTransport& transport,
    EventMonitor& monitor,
    PeerStream& peer
) {
    std::this_thread::sleep_for(30ms);
    const auto eventsBeforeStop = monitor.snapshot().size();
    const auto started = std::chrono::steady_clock::now();
    transport.stop_and_drain();
    const auto elapsed = std::chrono::steady_clock::now() - started;
    require(elapsed < 1'500ms, "Stop drains the idle Source read within its poll bound");
    require(!transport.running() && !transport.connected(),
            "Stop clears the Source transport generation");
    require(peer.observes_close(2s), "peer observes Source Stop on the TCP stream");
    std::this_thread::sleep_for(30ms);
    require(monitor.snapshot().size() == eventsBeforeStop,
            "Source emits no callbacks after stop_and_drain returns");
}

void run_source_transport_loopback() {
    WindowsSourceTransport transport;
    EventMonitor monitor;

    LoopbackPeer firstPeer;
    firstPeer.start();
    const WindowsSourceTransportIdentity firstIdentity{11, 21, 31};
    auto firstStream = exercise_generation(
        transport, monitor, firstPeer, firstIdentity, 301, 0x31);
    stop_and_require_idle_read_drain(transport, monitor, *firstStream);
    firstStream.reset();

    const auto beforeSecondGeneration = monitor.snapshot().size();
    LoopbackPeer secondPeer;
    secondPeer.start();
    const WindowsSourceTransportIdentity secondIdentity{12, 22, 32};
    auto secondStream = exercise_generation(
        transport, monitor, secondPeer, secondIdentity, 401, 0x72);
    secondStream->shutdown();
    require(monitor.wait_for([&](const Event& event) {
        return event.kind == EventKind::closed && event.identity == secondIdentity;
    }), "peer interruption closes the second Source generation");
    const auto eventsBeforeSecondDrain = monitor.snapshot().size();
    transport.stop_and_drain();
    require(!transport.running() && !transport.connected(),
            "second generation drains after remote interruption");
    std::this_thread::sleep_for(30ms);
    const auto secondEvents = monitor.snapshot();
    require(secondEvents.size() == eventsBeforeSecondDrain,
            "second generation emits no callback after transport drain");
    unsigned connectedEvents = 0;
    unsigned writeCompletions = 0;
    unsigned closedEvents = 0;
    std::vector<std::uint8_t> secondPayload;
    for (std::size_t index = beforeSecondGeneration; index < secondEvents.size(); ++index) {
        const auto& event = secondEvents[index];
        require(event.identity == secondIdentity,
                "second generation receives no stale identity callback");
        if (event.kind == EventKind::connected) {
            ++connectedEvents;
        } else if (event.kind == EventKind::bytes) {
            secondPayload.insert(secondPayload.end(), event.bytes.begin(), event.bytes.end());
        } else if (event.kind == EventKind::writeCompleted) {
            require(event.operation == 401 && event.success,
                    "second generation reports only its own write operation");
            ++writeCompletions;
        } else if (event.kind == EventKind::closed) {
            ++closedEvents;
        }
    }
    require(connectedEvents == 1 && writeCompletions == 1 && closedEvents == 1,
            "second generation reports one connect, write completion and close");
    require(secondPayload == payload(0x72, 12'347),
            "second generation has no stale bytes and preserves arbitrary read chunks");
}

}  // namespace

void run_windows_name_lookup_tests();

int main() {
    try {
        run_windows_name_lookup_tests();
        run_source_transport_loopback();
        std::cout << "ok: Windows Source Rust transport loopback, writes, Stop and reconnect PASS\n";
        return 0;
    } catch (const std::exception& error) {
        std::cerr << "FAIL: " << error.what() << '\n';
        return 1;
    }
}

#else

int main() { return 0; }

#endif
