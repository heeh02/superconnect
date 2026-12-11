#pragma once

#ifdef _WIN32

#include "presentation/receiver_session_inspector.hpp"

#include <windows.h>

#include <mutex>
#include <optional>

namespace superconnect {

/// Coalesces worker-thread receiver evidence into at most four UI repaints per second. It owns
/// only presentation copies and never feeds facts or commands back into media/network/input.
class WindowsSessionInspectorMailbox final {
public:
    static constexpr UINT wakeMessage = WM_APP + 4;
    static constexpr UINT_PTR timerId = 0x5343;

    void post(
        HWND window,
        std::uint64_t sessionGeneration,
        const ScReceiverProgressSnapshotV1& progress
    );
    [[nodiscard]] bool drain(HWND window);
    [[nodiscard]] std::optional<ReceiverSessionInspectorEvidence> current() const;
    void clear(HWND window) noexcept;

private:
    mutable std::mutex mutex_;
    std::optional<ReceiverSessionInspectorEvidence> pending_;
    std::optional<ReceiverSessionInspectorEvidence> current_;
    ReceiverSessionInspectorCadence cadence_;
    bool wakeScheduled_ = false;
};

}  // namespace superconnect

#endif
