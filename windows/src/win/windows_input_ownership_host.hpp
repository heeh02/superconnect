#pragma once

#ifdef _WIN32

#include "core/input_codec.hpp"
#include "input/input_ownership_driver.hpp"
#include "win/windows_input_capture.hpp"

#include <cstdint>
#include <atomic>
#include <functional>
#include <memory>
#include <optional>
#include <string>
#include <string_view>
#include <windows.h>

namespace superconnect {

/// UI-thread Win32 executor for Rust input-ownership effects. Hook install,
/// cursor capture and completion messaging stay native and serial.
class WindowsInputOwnershipHost final {
public:
    using SendInput = std::function<bool(const InputEvent&)>;
    using SendReset = std::function<bool(std::string)>;
    using ReportState = std::function<void(std::uint64_t, InputOwnershipState)>;
    using ReportFatal = std::function<void(std::uint64_t, std::uint32_t)>;
    using PhoneInput = std::function<bool(std::uint64_t, const InputEvent&)>;
    using PhoneReset = std::function<void(std::uint64_t, std::uint64_t, std::string, std::function<void(bool)>)>;

    static constexpr UINT releaseMessage = WM_APP + 1;
    static constexpr UINT phoneResetMessage = WM_APP + 31;

    WindowsInputOwnershipHost(
        HWND window,
        SendInput sendInput,
        SendReset sendReset,
        ReportState reportState,
        ReportFatal reportFatal,
        PhoneInput phoneInput = {}, PhoneReset phoneReset = {}
    );
    ~WindowsInputOwnershipHost();

    WindowsInputOwnershipHost(const WindowsInputOwnershipHost&) = delete;
    WindowsInputOwnershipHost& operator=(const WindowsInputOwnershipHost&) = delete;

    [[nodiscard]] bool available() const noexcept;
    [[nodiscard]] InputOwnershipState state() const noexcept;
    void begin(std::uint64_t generation);
    bool begin_phone(std::uint64_t generation);
    bool send_phone(const InputEvent& event);
    void settle_phone_reset();
    [[nodiscard]] bool phone_reset_pending() const noexcept { return phoneResetResult_ != nullptr; }
    [[nodiscard]] bool phone_mode() const noexcept { return phoneMode_; }
    void release(std::string reason);
    void connection_lost(std::uint64_t generation);
    void handle_raw_input(LPARAM value);
    void focus_lost();
    void complete_driver_release(std::uint64_t generation, std::uint64_t driverId);
    void shutdown();

private:
    struct PhoneResetResult {
        std::uint64_t generation = 0, resetId = 0;
        std::atomic<HWND> window{nullptr};
        std::atomic<bool> ready{false};
        bool success = false;
    };
    std::shared_ptr<PhoneResetResult> phoneResetResult_;
    struct DriverRelease {
        std::uint64_t generation = 0;
        std::uint64_t driverId = 0;
        bool operator==(const DriverRelease&) const = default;
    };

    void install_driver(std::uint64_t generation, std::uint64_t driverId);
    void send_reset(
        std::uint64_t generation,
        std::uint64_t resetId,
        std::string_view reason
    );
    void schedule_driver_release(std::uint64_t generation, std::uint64_t driverId);
    void escape_released();
    void ownership_changed(InputOwnershipState state);
    bool post_release(const DriverRelease& release) const noexcept;

    HWND window_ = nullptr;
    SendInput sendInput_;
    SendReset sendReset_;
    ReportState reportState_;
    ReportFatal reportFatal_;
    PhoneInput phoneInput_;
    PhoneReset phoneReset_;
    bool phoneMode_ = false;
    // A connection may own multiple capture leases; Rust Begin fences each lease monotonically.
    std::uint64_t sessionGeneration_ = 0;
    std::uint64_t ownershipGeneration_ = 0;
    std::unique_ptr<InputOwnershipDriver> ownership_;
    std::unique_ptr<WindowsInputCapture> capture_;
    std::optional<DriverRelease> scheduledRelease_;
    bool cursorHidden_ = false;
    bool shuttingDown_ = false;
};

}  // namespace superconnect

#endif
