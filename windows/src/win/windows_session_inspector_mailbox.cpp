#include "win/windows_session_inspector_mailbox.hpp"

#ifdef _WIN32

#include <algorithm>

namespace superconnect {

void WindowsSessionInspectorMailbox::post(
    HWND window,
    std::uint64_t sessionGeneration,
    const ScReceiverProgressSnapshotV1& progress
) {
    if (window == nullptr) return;
    std::scoped_lock lock(mutex_);
    pending_ = ReceiverSessionInspectorEvidence{sessionGeneration, progress};
    if (wakeScheduled_) return;
    wakeScheduled_ = true;
    if (!PostMessageW(window, wakeMessage, 0, 0)) wakeScheduled_ = false;
}

bool WindowsSessionInspectorMailbox::drain(HWND window) {
    const auto now = ReceiverSessionInspectorCadence::Clock::now();
    std::uint32_t delay = 0;
    {
        std::scoped_lock lock(mutex_);
        if (!pending_) {
            wakeScheduled_ = false;
            KillTimer(window, timerId);
            return false;
        }
        if (!cadence_.ready(now)) {
            delay = std::max<std::uint32_t>(1, cadence_.remaining_milliseconds(now));
        } else {
            current_ = pending_;
            pending_.reset();
            wakeScheduled_ = false;
            cadence_.did_publish(now);
        }
    }
    if (delay != 0) {
        if (SetTimer(window, timerId, delay, nullptr) == 0) {
            std::scoped_lock lock(mutex_);
            wakeScheduled_ = false;
        }
        return false;
    }
    KillTimer(window, timerId);
    return true;
}

std::optional<ReceiverSessionInspectorEvidence>
WindowsSessionInspectorMailbox::current() const {
    std::scoped_lock lock(mutex_);
    return current_;
}

void WindowsSessionInspectorMailbox::clear(HWND window) noexcept {
    if (window != nullptr) KillTimer(window, timerId);
    std::scoped_lock lock(mutex_);
    pending_.reset();
    current_.reset();
    cadence_.reset();
    wakeScheduled_ = false;
}

}  // namespace superconnect

#endif
