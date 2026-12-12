#pragma once

#ifdef _WIN32

#include <d3d11.h>
#include <wrl/client.h>

#include <chrono>
#include <condition_variable>
#include <cstdint>
#include <deque>
#include <mutex>
#include <utility>

namespace superconnect {

/// The encoder holds its worker mutex across queue and generation state changes.
/// Only take() releases the lock while the worker waits.
class MfH264SourceQueue final {
public:
    struct Frame {
        Microsoft::WRL::ComPtr<ID3D11Texture2D> texture;
        std::uint64_t sourceFrameId = 0;
        std::int64_t compositorTime = 0;
        DXGI_MODE_ROTATION rotation = DXGI_MODE_ROTATION_IDENTITY;
    };

    enum class Result { frame, stopped, timeout };

    void reset() {
        frames_.clear();
        stopping_ = false;
    }

    void stop() {
        stopping_ = true;
        ready_.notify_one();
    }

    bool stopping() const { return stopping_; }

    bool push(Frame frame) {
        if (stopping_) return false;
        if (frames_.size() >= kMaximumPendingFrames) {
            // Keep the front frames, coalescing only the newest pending input.
            if (frame.sourceFrameId <= frames_.back().sourceFrameId
                || frame.compositorTime <= frames_.back().compositorTime) return false;
            frames_.back() = std::move(frame);
        } else {
            frames_.push_back(std::move(frame));
        }
        ready_.notify_one();
        return true;
    }

    Result take(
        std::unique_lock<std::mutex>& lock,
        bool outputPending,
        Frame& frame,
        std::chrono::milliseconds timeout = std::chrono::seconds(5)
    ) {
        const auto hasWork = [this] { return stopping_ || !frames_.empty(); };
        // NEED_MORE_INPUT is normal after emitting a sample. Bound the wait only if
        // output is still owed: a serial producer cannot submit another input until
        // that sample arrives. A burst producer can continue feeding the transform.
        if (!outputPending) {
            ready_.wait(lock, hasWork);
        } else if (!ready_.wait_for(lock, timeout, hasWork)) {
            return Result::timeout;
        }
        if (frames_.empty()) return Result::stopped;
        frame = std::move(frames_.front());
        frames_.pop_front();
        return Result::frame;
    }

private:
    static constexpr std::size_t kMaximumPendingFrames = 3;
    std::condition_variable ready_;
    std::deque<Frame> frames_;
    bool stopping_ = false;
};

}  // namespace superconnect

#endif
