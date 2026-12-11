#include "win/windows_source_controller.hpp"

#ifdef _WIN32

#include <utility>

namespace superconnect {

WindowsSourceController::WindowsSourceController(WindowsSourceRuntime& runtime) noexcept
    : runtime_(runtime) {}

bool WindowsSourceController::create_controls(HWND parent) {
    if (parent == nullptr || parent_ != nullptr) return false;
    parent_ = parent;
    if (!view_.create_controls(
            parent,
            [this](WindowsSourceShareIntent intent) {
                if (!sourceAuthorized_) return;
                pendingShare_ = std::move(intent);
                update_controls();
            },
            [this] { request_stop(); })) {
        parent_ = nullptr;
        return false;
    }
    update_controls();
    return true;
}

void WindowsSourceController::destroy_controls() noexcept {
    view_.destroy_controls();
    pendingShare_.reset();
    parent_ = nullptr;
}

void WindowsSourceController::layout_controls() { view_.layout_controls(); }

void WindowsSourceController::update_controls() {
    const auto snapshot = runtime_.snapshot();
    view_.update_controls(
        snapshot, sourceAuthorized_, pendingShare_.has_value() || snapshot.sourceStartQueued);
}

void WindowsSourceController::set_receiver_fullscreen(bool fullscreen) {
    view_.set_receiver_fullscreen(fullscreen);
    update_controls();
}

bool WindowsSourceController::handle_command(WPARAM wParam) {
    const bool handled = view_.handle_command(wParam);
    update_controls();
    return handled;
}

void WindowsSourceController::request_stop() {
    pendingShare_.reset();
    static_cast<void>(runtime_.stop());
    update_controls();
}

bool WindowsSourceController::needs_receiver_stopped() const noexcept {
    return pendingShare_.has_value();
}

bool WindowsSourceController::blocks_receiver_start() const noexcept {
    return source_active();
}

void WindowsSourceController::receiver_stopped() {
    if (!pendingShare_) return;
    if (!sourceAuthorized_) {
        pendingShare_.reset();
        update_controls();
        return;
    }
    const auto intent = std::move(*pendingShare_);
    pendingShare_.reset();
    static_cast<void>(runtime_.share(intent, true));
    update_controls();
}

void WindowsSourceController::on_commercial_changed(bool sourceAuthorized) {
    sourceAuthorized_ = sourceAuthorized;
    if (!sourceAuthorized_) {
        const auto snapshot = runtime_.snapshot();
        const bool needsStop = pendingShare_.has_value()
            || snapshot.sourceStartQueued
            || snapshot.state != WindowsSourceRuntimeState::idle;
        pendingShare_.reset();
        if (needsStop) static_cast<void>(runtime_.stop());
        update_controls();
        return;
    }
    update_controls();
}

bool WindowsSourceController::source_active() const noexcept {
    const auto snapshot = runtime_.snapshot();
    return pendingShare_.has_value()
        || snapshot.sourceStartQueued
        || snapshot.state != WindowsSourceRuntimeState::idle;
}

void WindowsSourceController::shutdown() noexcept { runtime_.shutdown(); }

WindowsSourceRuntimeSnapshot WindowsSourceController::snapshot() const noexcept {
    return runtime_.snapshot();
}

}  // namespace superconnect

#endif
