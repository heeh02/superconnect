#include "win/windows_receiver_server.hpp"
#include "core/rust_input_ownership.hpp"
#include "core/rust_receiver_progress.hpp"
#include "win/windows_transport_endpoint.hpp"

#ifdef _WIN32

#include <algorithm>
#include <array>
#include <chrono>
#include <string>
#include <utility>

namespace superconnect {

namespace {

constexpr std::array<std::uint64_t, 5> kListenerRetryDelaysMs{
    250, 500, 1'000, 2'000, 5'000,
};
constexpr auto kAcceptPoll = std::chrono::milliseconds(100);
constexpr std::uint32_t kRustAcceptPollMs = 10;

}  // namespace

bool WindowsReceiverServer::start(std::uint16_t port, bool loopbackOnly) {
    if (port == 0) return false;
    if (!listenerGate_ || !listenerGate_()) {
        log("receiver admission is not authorized; listener remains closed");
        present(ReceiverPresentationFact::listenerFailed);
        return false;
    }
    if (running_.exchange(true)) return true;
    if (!admission_.available()
        || sc_windows_admission_active_marker_v1() != 1
        || sc_windows_capability_active_marker_v1() != 1
        || sc_windows_input_ownership_active_marker_v1() != 1
        || sc_windows_listener_lifecycle_active_marker_v1() != 1
        || sc_windows_receiver_progress_active_marker_v1() != 1
        || sc_windows_session_active_marker_v1() != 1) {
        running_ = false;
        log("Required Rust receiver core unavailable; receiver remains closed");
        present(ReceiverPresentationFact::listenerFailed);
        return false;
    }

    if (sc_transport_api_version_v1() != SC_TRANSPORT_API_VERSION_V1
        || sc_transport_cancel_new_v1(&listenerCancel_) != SC_TRANSPORT_OK
        || listenerCancel_ == nullptr) {
        listenerCancel_ = nullptr;
        running_ = false;
        log("Rust TCP transport unavailable; receiver remains closed");
        present(ReceiverPresentationFact::listenerFailed);
        return false;
    }

    listenPort_ = port;
    listenLoopbackOnly_ = loopbackOnly;
    listenerFailed_ = false;
    ListenerLifecycleDriverCallbacks listenerCallbacks{
        .startListener = [this](ListenerRoute route, std::uint64_t endpoint,
                                std::uint64_t attempt) {
            start_listener_effect(route, endpoint, attempt);
        },
        .stopListener = [this](ListenerRoute route, std::uint64_t attempt) {
            stop_listener_effect(route, attempt);
        },
        .armTimer = [this](ListenerRoute route, std::uint64_t token, std::uint64_t delayMs) {
            arm_listener_timer(route, token, delayMs);
        },
        .cancelTimer = [this](ListenerRoute route, std::uint64_t token) {
            cancel_listener_timer(route, token);
        },
        .status = [this](const ScListenerLifecycleEffectV1& effect) {
            publish_listener_status(effect);
        },
        .fatal = [this] { fail_listener_closed(); },
    };
    listenerLifecycle_ = std::make_unique<ListenerLifecycleDriver>(
        std::move(listenerCallbacks), true, kListenerRetryDelaysMs
    );
    if (!listenerLifecycle_->available()) {
        listenerLifecycle_.reset();
        running_ = false;
        static_cast<void>(sc_transport_cancel_free_v1(listenerCancel_));
        listenerCancel_ = nullptr;
        log("Rust listener lifecycle unavailable; receiver remains closed");
        present(ReceiverPresentationFact::listenerFailed);
        return false;
    }

    writerThread_ = std::jthread([this](std::stop_token token) { writer_loop(token); });
    listenerThread_ = std::jthread([this](std::stop_token token) { listener_loop(token); });
    return true;
}

void WindowsReceiverServer::stop() {
    if (!running_ && !listenerThread_.joinable() && !writerThread_.joinable()) return;
    // The listener owner completes an authenticated close before the stream is shut down.
    listenerThread_.request_stop();
    if (listenerCancel_ != nullptr) {
        static_cast<void>(sc_transport_cancel_v1(listenerCancel_));
    }
    listenerReady_.notify_all();
    if (listenerThread_.joinable()) listenerThread_.join();
    running_ = false;

    const auto activeStream = clientStream_.load();
    if (activeStream != nullptr) {
        flush_for(activeStream);
        shutdown_stream(activeStream);
    }
    {
        std::scoped_lock lock(queueMutex_);
        for (auto& item : queue_) {
            complete_outbound(item, false);
            outstandingBytes_ -= item.bytes.size();
            std::fill(item.bytes.begin(), item.bytes.end(), std::uint8_t{0});
        }
        queue_.clear();
    }
    writerThread_.request_stop();
    listenerReady_.notify_all();
    queueReady_.notify_all();
    if (writerThread_.joinable()) writerThread_.join();
    listenerLifecycle_.reset();
    {
        std::scoped_lock lock(sessionMutex_);
        session_.reset();
        controlBinding_.reset();
        controlBindingOwner_ = 0;
        controlBindingStream_ = nullptr;
    }
    {
        std::scoped_lock lock(queueMutex_);
        queue_.clear();
        outstandingBytes_ = 0;
    }
    const auto leftoverStream = clientStream_.exchange(nullptr);
    if (leftoverStream != nullptr) {
        static_cast<void>(sc_transport_stream_free_v1(leftoverStream));
    }
    if (listenerCancel_ != nullptr) {
        static_cast<void>(sc_transport_cancel_free_v1(listenerCancel_));
        listenerCancel_ = nullptr;
    }
    log("receiver stopped");
}

void WindowsReceiverServer::listener_loop(std::stop_token token) {
    listenerStop_ = token;
    const auto close_for_listener_gate = [this] {
        if (listenerGate_ && listenerGate_()) return false;
        fail_listener_closed();
        shutdown_stream(clientStream_.load());
        running_ = false;
        queueReady_.notify_all();
        return true;
    };
    if (close_for_listener_gate()) {
        if (listenerLifecycle_) listenerLifecycle_->stop();
        return;
    }
    listenerLifecycle_->start();
    while (!token.stop_requested() && running_ && !listenerFailed_) {
        if (close_for_listener_gate()) break;
        if (listenerTimerToken_ != 0) {
            const auto expectedToken = listenerTimerToken_;
            const auto deadline = listenerTimerDeadline_;
            std::unique_lock lock(listenerWaitMutex_);
            const bool interrupted = listenerReady_.wait_until(lock, deadline, [this, &token,
                                                                                expectedToken] {
                return token.stop_requested() || !running_ || listenerFailed_
                    || listenerTimerToken_ != expectedToken;
            });
            lock.unlock();
            if (!interrupted && listenerTimerToken_ == expectedToken) {
                listenerTimerToken_ = 0;
                listenerLifecycle_->timer_fired(ListenerRoute::wired, expectedToken);
            }
            continue;
        }

        auto* listener = listenHandle_.load();
        if (listener == nullptr) {
            std::unique_lock lock(listenerWaitMutex_);
            listenerReady_.wait_for(lock, kAcceptPoll, [this, &token] {
                return token.stop_requested() || !running_ || listenerFailed_
                    || listenerTimerToken_ != 0 || listenHandle_.load() != nullptr;
            });
            continue;
        }

        ScTransportEndpointV1 remote = SC_TRANSPORT_ENDPOINT_V1_INIT;
        ScTransportStreamHandleV1* accepted = nullptr;
        const auto status = sc_transport_listener_accept_v1(
            listener, listenerCancel_, &remote, &accepted);
        if (status == SC_TRANSPORT_OK && accepted != nullptr) {
            if (running_ && !token.stop_requested()) {
                accept_ready_client(accepted, remote);
            } else {
                shutdown_stream(accepted);
                static_cast<void>(sc_transport_stream_free_v1(accepted));
            }
            continue;
        }
        if (status == SC_TRANSPORT_CANCELLED
            && (token.stop_requested() || !running_)) {
            break;
        }
        if (running_ && !token.stop_requested()) {
            log("Rust TCP accept failed with transport status "
                + std::to_string(status));
            listener_transport_failed();
        }
    }
    if (listenerLifecycle_) listenerLifecycle_->stop();
}

void WindowsReceiverServer::start_listener_effect(
    ListenerRoute route,
    std::uint64_t endpoint,
    std::uint64_t attempt
) {
    if ((!listenerGate_ || !listenerGate_())
        || route != ListenerRoute::wired || endpoint != 0 || attempt == 0
        || listenerAttempt_ != 0 || listenHandle_.load() != nullptr) {
        fail_listener_closed();
        return;
    }

    const auto local = windows_transport_listener_endpoint(
        listenPort_, listenLoopbackOnly_);
    ScTransportListenOptionsV1 options = SC_TRANSPORT_LISTEN_OPTIONS_V1_INIT;
    options.backlog = 4;
    options.accept_poll_interval_ms = kRustAcceptPollMs;
    options.address_policy = SC_TRANSPORT_ADDRESS_EXCLUSIVE;
    options.accepted_stream_flags =
        SC_TRANSPORT_STREAM_BLOCKING | SC_TRANSPORT_STREAM_NODELAY;
    options.read_timeout_ms = 1'000;
    options.write_timeout_ms = 0;
    ScTransportListenerHandleV1* listener = nullptr;
    const auto status = sc_transport_listener_new_v1(&local, &options, &listener);
    if (status != SC_TRANSPORT_OK || listener == nullptr) {
        log("Rust TCP bind failed on port " + std::to_string(listenPort_)
            + " with transport status " + std::to_string(status));
        listenerLifecycle_->bind_failed(route, attempt);
        return;
    }

    listenerAttempt_ = attempt;
    listenHandle_ = listener;
    listenerLifecycle_->bind_succeeded(route, attempt);
    listenerReady_.notify_all();
}

void WindowsReceiverServer::stop_listener_effect(ListenerRoute route, std::uint64_t attempt) {
    if (route != ListenerRoute::wired || attempt == 0 || attempt != listenerAttempt_) return;
    auto* listener = listenHandle_.exchange(nullptr);
    listenerAttempt_ = 0;
    if (listener != nullptr) {
        static_cast<void>(sc_transport_listener_free_v1(listener));
    }
    listenerReady_.notify_all();
}

void WindowsReceiverServer::arm_listener_timer(
    ListenerRoute route,
    std::uint64_t token,
    std::uint64_t delayMs
) {
    if (route != ListenerRoute::wired || token == 0 || delayMs == 0
        || listenerTimerToken_ != 0) {
        fail_listener_closed();
        return;
    }
    listenerTimerToken_ = token;
    listenerTimerDeadline_ = std::chrono::steady_clock::now()
        + std::chrono::milliseconds(delayMs);
    listenerReady_.notify_all();
}

void WindowsReceiverServer::cancel_listener_timer(ListenerRoute route, std::uint64_t token) {
    if (route != ListenerRoute::wired || token == 0 || token != listenerTimerToken_) return;
    listenerTimerToken_ = 0;
    listenerReady_.notify_all();
}

void WindowsReceiverServer::publish_listener_status(
    const ScListenerLifecycleEffectV1& effect
) {
    if (effect.route != SC_LISTENER_ROUTE_WIRED) return;
    if (effect.status == SC_LISTENER_STATUS_IDENTIFIER_SPACE_EXHAUSTED) {
        present(ReceiverPresentationFact::listenerFailed);
        fail_listener_closed();
        return;
    }
    switch (effect.status) {
    case SC_LISTENER_STATUS_BINDING:
        present(ReceiverPresentationFact::listenerBinding);
        break;
    case SC_LISTENER_STATUS_LISTENING:
        present(ReceiverPresentationFact::listenerListening);
        break;
    case SC_LISTENER_STATUS_RETRY_SCHEDULED:
        present(
            ReceiverPresentationFact::listenerRetryScheduled,
            0,
            static_cast<std::uint32_t>(effect.delay_ms)
        );
        break;
    default:
        break;
    }
}

void WindowsReceiverServer::fail_listener_closed() {
    if (listenerFailed_.exchange(true)) return;
    auto* listener = listenHandle_.exchange(nullptr);
    listenerAttempt_ = 0;
    listenerTimerToken_ = 0;
    if (listener != nullptr) {
        static_cast<void>(sc_transport_listener_free_v1(listener));
    }
    listenerReady_.notify_all();
    log("Rust listener lifecycle failed closed");
    present(ReceiverPresentationFact::listenerFailed);
}

void WindowsReceiverServer::listener_transport_failed() {
    const auto attempt = listenerAttempt_;
    auto* listener = listenHandle_.exchange(nullptr);
    listenerAttempt_ = 0;
    if (listener != nullptr) {
        static_cast<void>(sc_transport_listener_free_v1(listener));
    }
    if (attempt != 0) listenerLifecycle_->bind_failed(ListenerRoute::wired, attempt);
}

void WindowsReceiverServer::accept_ready_client(
    ScTransportStreamHandleV1* stream,
    const ScTransportEndpointV1& remote
) {
    if (stream == nullptr) return;
    if (!listenerGate_ || !listenerGate_()) {
        shutdown_stream(stream);
        static_cast<void>(sc_transport_stream_free_v1(stream));
        fail_listener_closed();
        running_ = false;
        return;
    }
    const auto owner = allocate_owner();
    if (owner == 0) {
        log("admission owner identity exhausted; receiver fails closed");
        shutdown_stream(stream);
        static_cast<void>(sc_transport_stream_free_v1(stream));
        return;
    }
    {
        std::scoped_lock lock(queueMutex_);
        clientStream_ = stream;
    }
    clientOwner_ = owner;
    run_client(stream, remote, owner);
    clientOwner_ = 0;
    std::uint64_t stoppedOwner = owner;
    static_cast<void>(stopPeerOwner_.compare_exchange_strong(stoppedOwner, 0));

    flush_for(stream);
    shutdown_stream(stream);
    for (;;) {
        bool released = false;
        {
            std::unique_lock lock(queueMutex_);
            std::erase_if(queue_, [this, stream](Outbound& item) {
                if (item.stream != stream) return false;
                complete_outbound(item, false);
                outstandingBytes_ -= item.bytes.size();
                std::fill(item.bytes.begin(), item.bytes.end(), 0);
                return true;
            });
            if (writingStream_.load() != stream) {
                ScTransportStreamHandleV1* expected = stream;
                released = clientStream_.compare_exchange_strong(expected, nullptr);
            } else {
                queueReady_.wait(lock, [this, stream] {
                    return writingStream_.load() != stream;
                });
            }
        }
        queueReady_.notify_all();
        if (released) {
            static_cast<void>(sc_transport_stream_free_v1(stream));
            break;
        }
        if (clientStream_.load() != stream) break;
    }
}

void WindowsReceiverServer::shutdown_stream(
    ScTransportStreamHandleV1* stream
) noexcept {
    if (stream != nullptr) {
        static_cast<void>(sc_transport_stream_shutdown_v1(stream));
    }
}

}  // namespace superconnect

#endif
