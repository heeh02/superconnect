#include "win/windows_input_ownership_host.hpp"

#ifdef _WIN32

#include <utility>
#include <limits>

namespace superconnect {

WindowsInputOwnershipHost::WindowsInputOwnershipHost(
    HWND window,
    SendInput sendInput,
    SendReset sendReset,
    ReportState reportState,
    ReportFatal reportFatal,
    PhoneInput phoneInput, PhoneReset phoneReset
) : window_(window),
    sendInput_(std::move(sendInput)),
    sendReset_(std::move(sendReset)),
    reportState_(std::move(reportState)),
    reportFatal_(std::move(reportFatal)),
    phoneInput_(std::move(phoneInput)), phoneReset_(std::move(phoneReset)) {
    ownership_ = std::make_unique<InputOwnershipDriver>(InputOwnershipDriverCallbacks{
        .installDriver = [this](std::uint64_t generation, std::uint64_t driverId) {
            install_driver(generation, driverId);
        },
        .sendRemoteReset = [this](
            std::uint64_t generation,
            std::uint64_t resetId,
            std::string_view reason
        ) { send_reset(generation, resetId, reason); },
        .releaseDriver = [this](std::uint64_t generation, std::uint64_t driverId) {
            schedule_driver_release(generation, driverId);
        },
        .ownershipChanged = [this](std::uint64_t, InputOwnershipState value) {
            ownership_changed(value);
            if (reportState_) reportState_(sessionGeneration_, value);
        },
        .fatal = [this](std::uint64_t, std::uint32_t reason) {
            if (reportFatal_) reportFatal_(sessionGeneration_, reason);
        },
    });
    capture_ = std::make_unique<WindowsInputCapture>(
        *ownership_,
        [this](const InputEvent& event) {
            if (sendInput_) static_cast<void>(sendInput_(event));
        },
        [this] { escape_released(); }
    );
}

WindowsInputOwnershipHost::~WindowsInputOwnershipHost() {
    shutdown();
}

bool WindowsInputOwnershipHost::available() const noexcept {
    return ownership_ && ownership_->available();
}

InputOwnershipState WindowsInputOwnershipHost::state() const noexcept {
    return ownership_ ? ownership_->state() : InputOwnershipState::local;
}

void WindowsInputOwnershipHost::begin(std::uint64_t generation) {
    if (!ownership_ || shuttingDown_ || generation == 0 || state() != InputOwnershipState::local
        || ownershipGeneration_ == std::numeric_limits<std::uint64_t>::max()) return;
    sessionGeneration_ = generation;
    ownership_->begin(++ownershipGeneration_);
}

bool WindowsInputOwnershipHost::begin_phone(std::uint64_t generation) {
    if (!ownership_ || shuttingDown_ || !phoneInput_ || !phoneReset_ || !IsWindow(window_)) return false;
    if (state() == InputOwnershipState::local) {
        phoneMode_ = true;
        begin(generation);
    }
    return phoneMode_ && sessionGeneration_ == generation && state() == InputOwnershipState::remote;
}

bool WindowsInputOwnershipHost::send_phone(const InputEvent& event) {
    return phoneMode_ && !shuttingDown_ && ownership_ && phoneInput_
        && event.tool == InputTool::mouse && event.pointerId == 1
        && ownership_->route_input(InputOwnershipKind::pointer)
        && phoneInput_(sessionGeneration_, event);
}

void WindowsInputOwnershipHost::release(std::string reason) {
    if (phoneMode_ && GetCapture() == window_) ReleaseCapture();
    if (ownership_ && state() != InputOwnershipState::local) {
        ownership_->release_requested(std::move(reason));
    }
}

void WindowsInputOwnershipHost::connection_lost(std::uint64_t generation) {
    if (ownership_ && generation == sessionGeneration_)
        ownership_->connection_lost(ownership_->generation(), "disconnect");
}

void WindowsInputOwnershipHost::handle_raw_input(LPARAM value) {
    if (capture_) capture_->handle_raw_input(value);
}

void WindowsInputOwnershipHost::focus_lost() {
    if (capture_ && state() != InputOwnershipState::local
        && state() != InputOwnershipState::releasing) {
        capture_->release_for_focus_loss();
    }
}

void WindowsInputOwnershipHost::install_driver(
    std::uint64_t generation,
    std::uint64_t driverId
) {
    // Window messages are the absolute driver. It never installs/suppresses global raw hooks.
    const bool installed = phoneMode_ ? IsWindow(window_) != FALSE : capture_ && capture_->install(window_);
    if (!ownership_) return;
    if (installed) ownership_->driver_ready(generation, driverId);
    else ownership_->driver_failed(generation, driverId);
}

void WindowsInputOwnershipHost::send_reset(
    std::uint64_t generation,
    std::uint64_t resetId,
    std::string_view reason
) {
    if (phoneMode_ && phoneReset_) {
        auto result = std::make_shared<PhoneResetResult>();
        result->generation = generation; result->resetId = resetId; result->window = window_;
        phoneResetResult_ = result;
        phoneReset_(sessionGeneration_, resetId, std::string(reason), [weak = std::weak_ptr(result)](bool success) {
            if (const auto result = weak.lock()) {
                result->success = success;
                result->ready.store(true);
                if (const HWND window = result->window.load()) PostMessageW(window, phoneResetMessage, 0, 0);
            }
        });
        return;
    }
    const bool sent = sendReset_ && sendReset_(std::string(reason));
    if (ownership_) ownership_->reset_send_settled(generation, resetId, sent);
}

void WindowsInputOwnershipHost::settle_phone_reset() {
    const auto result = phoneResetResult_;
    if (!result || !result->ready.load()) return;
    phoneResetResult_.reset();
    if (ownership_) ownership_->reset_send_settled(result->generation, result->resetId, result->success);
}

void WindowsInputOwnershipHost::schedule_driver_release(
    std::uint64_t generation,
    std::uint64_t driverId
) {
    const DriverRelease release{generation, driverId};
    scheduledRelease_ = release;
    if (capture_ && capture_->right_alt_held()) return;
    if (!post_release(release)) complete_driver_release(generation, driverId);
}

void WindowsInputOwnershipHost::escape_released() {
    if (!scheduledRelease_) return;
    const auto release = *scheduledRelease_;
    if (!post_release(release)) {
        complete_driver_release(release.generation, release.driverId);
    }
}

bool WindowsInputOwnershipHost::post_release(const DriverRelease& release) const noexcept {
    return window_ != nullptr && PostMessageW(
        window_, releaseMessage,
        static_cast<WPARAM>(release.generation),
        static_cast<LPARAM>(release.driverId)
    );
}

void WindowsInputOwnershipHost::complete_driver_release(
    std::uint64_t generation,
    std::uint64_t driverId
) {
    const DriverRelease completion{generation, driverId};
    if (!scheduledRelease_ || *scheduledRelease_ != completion) return;
    if (capture_ && capture_->right_alt_held() && !shuttingDown_) return;
    scheduledRelease_.reset();
    if (capture_) capture_->uninstall();
    ReleaseCapture();
    if (cursorHidden_) {
        ShowCursor(TRUE);
        cursorHidden_ = false;
    }
    if (window_ != nullptr) InvalidateRect(window_, nullptr, TRUE);
    if (ownership_) ownership_->driver_released(generation, driverId);
}

void WindowsInputOwnershipHost::ownership_changed(InputOwnershipState value) {
    if (value == InputOwnershipState::local) phoneMode_ = false;
    if (value == InputOwnershipState::remote && window_ != nullptr && !phoneMode_) {
        SetCapture(window_);
        if (!cursorHidden_) {
            ShowCursor(FALSE);
            cursorHidden_ = true;
        }
    }
    if (window_ != nullptr) InvalidateRect(window_, nullptr, TRUE);
}

void WindowsInputOwnershipHost::shutdown() {
    if (shuttingDown_) return;
    shuttingDown_ = true;
    if (phoneMode_ && GetCapture() == window_) ReleaseCapture();
    window_ = nullptr;
    release("application_exit");
    if (scheduledRelease_) {
        const auto release = *scheduledRelease_;
        complete_driver_release(release.generation, release.driverId);
    }
    if (capture_) capture_->uninstall();
    if (phoneResetResult_) phoneResetResult_->window.store(nullptr);
    phoneResetResult_.reset();
    if (cursorHidden_) {
        ShowCursor(TRUE);
        cursorHidden_ = false;
    }
}

}  // namespace superconnect

#endif
