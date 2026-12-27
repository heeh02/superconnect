#include "win/windows_receiver_server.hpp"

#ifdef _WIN32

#include <algorithm>
#include <chrono>
#include <string>
#include <utility>

namespace superconnect {

// Reliable close and final ACK share the existing per-item scheduler completion.
// Completion proves local socket-write completion, not remote receipt.
void WindowsReceiverServer::writer_loop(std::stop_token token) {
    while (!token.stop_requested()) {
        Outbound item;
        {
            std::unique_lock lock(queueMutex_);
            queueReady_.wait(lock, token, [this] { return !queue_.empty() || !running_; });
            if (token.stop_requested() || (!running_ && queue_.empty())) return;
            item = std::move(queue_.front());
            queue_.pop_front();
            writingStream_ = item.stream;
        }
        if (item.stream == nullptr || item.stream != clientStream_.load()) {
            complete_outbound(item, false);
            std::fill(item.bytes.begin(), item.bytes.end(), std::uint8_t{0});
            {
                std::scoped_lock lock(queueMutex_);
                outstandingBytes_ -= item.bytes.size();
                writingStream_ = nullptr;
            }
            queueReady_.notify_all();
            continue;
        }

        ScTransportWriteReportV1 report = SC_TRANSPORT_WRITE_REPORT_V1_INIT;
        const auto status = sc_transport_stream_write_all_v1(
            item.stream, item.bytes.data(), item.bytes.size(), &report);
        const bool written = status == SC_TRANSPORT_OK
            && report.status == SC_TRANSPORT_OK
            && report.bytes_accepted == item.bytes.size()
            && report.bytes_written == item.bytes.size();
        // The listener can free the stream as soon as writingStream_ is
        // cleared. Finish the failure shutdown while the writer still owns it.
        if (!written) shutdown_stream(item.stream);
        complete_outbound(item, written);
        const auto byteCount = item.bytes.size();
        std::fill(item.bytes.begin(), item.bytes.end(), std::uint8_t{0});
        {
            std::scoped_lock lock(queueMutex_);
            outstandingBytes_ -= byteCount;
            writingStream_ = nullptr;
        }
        queueReady_.notify_all();
        if (!written) {
            log("Rust TCP write failed with transport status " + std::to_string(status)
                + " and OS error " + std::to_string(report.os_error));
        }
    }
}

bool WindowsReceiverServer::enqueue(
    ScTransportStreamHandleV1* stream,
    std::vector<std::uint8_t> bytes,
    OutboundClass classification,
    std::shared_ptr<FinalAckCompletion> completion
) {
    if (!running_ || stream == nullptr) {
        std::fill(bytes.begin(), bytes.end(), std::uint8_t{0});
        return false;
    }
    bool reliableOverflow = false;
    bool accepted = false;
    {
        std::scoped_lock lock(queueMutex_);
        if (!running_ || stream != clientStream_.load()) {
            std::fill(bytes.begin(), bytes.end(), std::uint8_t{0});
            return false;
        }
        if (classification != OutboundClass::reliable) {
            // Only replace the immediate tail. Searching farther back could move a
            // post-click motion ahead of the click and reverse observable input order.
            if (!queue_.empty() && queue_.back().stream == stream
                && queue_.back().classification == classification) {
                const auto previousBytes = queue_.back().bytes.size();
                const auto retainedBytes = outstandingBytes_ - previousBytes;
                if (retainedBytes > kHardQueueByteLimit
                    || bytes.size() > kHardQueueByteLimit - retainedBytes) {
                    std::fill(bytes.begin(), bytes.end(), std::uint8_t{0});
                    return false;
                }
                std::fill(queue_.back().bytes.begin(), queue_.back().bytes.end(),
                          std::uint8_t{0});
                queue_.back().bytes = std::move(bytes);
                outstandingBytes_ = retainedBytes + queue_.back().bytes.size();
                return true;
            }
        }

        const auto outstandingItems = queue_.size()
            + (writingStream_.load() == nullptr ? 0U : 1U);
        const bool softLimitReached = outstandingItems >= kSoftQueueLimit
            || outstandingBytes_ >= kSoftQueueByteLimit
            || bytes.size() > kSoftQueueByteLimit
                - std::min(outstandingBytes_, kSoftQueueByteLimit);
        if (softLimitReached) {
            const auto preferred = classification == OutboundClass::receiverProgress
                ? OutboundClass::receiverProgress : OutboundClass::pointerMotion;
            auto stale = std::find_if(queue_.begin(), queue_.end(),
                [preferred](const Outbound& item) {
                    return item.classification == preferred;
                });
            if (stale == queue_.end()
                && classification != OutboundClass::receiverProgress) {
                stale = std::find_if(queue_.begin(), queue_.end(),
                    [](const Outbound& item) {
                        return item.classification == OutboundClass::receiverProgress;
                    });
            }
            if (stale != queue_.end()) {
                outstandingBytes_ -= stale->bytes.size();
                std::fill(stale->bytes.begin(), stale->bytes.end(), std::uint8_t{0});
                queue_.erase(stale);
            } else if (classification != OutboundClass::reliable) {
                std::fill(bytes.begin(), bytes.end(), std::uint8_t{0});
                return false;
            }
        }
        const auto currentOutstandingItems = queue_.size()
            + (writingStream_.load() == nullptr ? 0U : 1U);
        const bool exceedsHardItems = currentOutstandingItems >= kHardQueueLimit;
        const bool exceedsHardBytes = outstandingBytes_ > kHardQueueByteLimit
            || bytes.size() > kHardQueueByteLimit
                - std::min(outstandingBytes_, kHardQueueByteLimit);
        if (exceedsHardItems || exceedsHardBytes) {
            reliableOverflow = classification == OutboundClass::reliable;
            // accept_ready_client retires the handle under this lock. Complete
            // shutdown before it can release the current client's stream.
            if (reliableOverflow) shutdown_stream(stream);
            else std::fill(bytes.begin(), bytes.end(), std::uint8_t{0});
        } else {
            outstandingBytes_ += bytes.size();
            queue_.push_back({stream, std::move(bytes), classification, std::move(completion)});
            accepted = true;
        }
    }
    if (reliableOverflow) {
        // Never silently lose a click/key edge or input_reset. Closing the session
        // makes the Mac's teardown release every held input state deterministically.
        log("reliable output queue overflow; closing session");
        std::fill(bytes.begin(), bytes.end(), std::uint8_t{0});
        return false;
    }
    if (!accepted) return false;
    queueReady_.notify_one();
    return true;
}

bool WindowsReceiverServer::send_reliable_and_wait(
    ScTransportStreamHandleV1* stream,
    std::vector<std::uint8_t> bytes,
    std::uint64_t operation,
    std::uint64_t generation
) {
    if (operation == 0 || generation == 0) {
        std::fill(bytes.begin(), bytes.end(), std::uint8_t{0});
        return false;
    }
    auto completion = std::make_shared<FinalAckCompletion>();
    completion->operation = operation;
    completion->generation = generation;
    if (!enqueue(stream, std::move(bytes), OutboundClass::reliable, completion)) return false;
    std::unique_lock lock(completion->mutex);
    const bool completed = completion->ready.wait_for(
        lock, std::chrono::seconds(5), [&] { return completion->completed; });
    if (!completed) {
        log("reliable writer completion timed out");
        shutdown_stream(stream);
        return false;
    }
    return completion->success && completion->operation == operation
        && completion->generation == generation;
}

void WindowsReceiverServer::complete_outbound(Outbound& item, bool success) {
    const auto completion = item.completion;
    if (!completion) return;
    {
        std::scoped_lock lock(completion->mutex);
        if (completion->completed) return;
        completion->completed = true;
        completion->success = success;
    }
    completion->ready.notify_all();
    if (completion->onComplete) completion->onComplete(success);
}

void WindowsReceiverServer::flush_for(ScTransportStreamHandleV1* stream) {
    if (stream == nullptr) return;
    std::unique_lock lock(queueMutex_);
    queueReady_.wait_for(lock, std::chrono::milliseconds(250), [this, stream] {
        const bool queued = std::any_of(queue_.begin(), queue_.end(),
            [stream](const Outbound& item) { return item.stream == stream; });
        return !queued && writingStream_.load() != stream;
    });
}

}  // namespace superconnect

#endif
