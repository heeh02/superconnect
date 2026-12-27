#pragma once

#include "presentation/receiver_presentation.hpp"

namespace superconnect {

struct ReceiverUiRect {
    int x = 0;
    int y = 0;
    int width = 0;
    int height = 0;

    [[nodiscard]] bool contains(int px, int py) const noexcept {
        return px >= x && py >= y && px < x + width && py < y + height;
    }
};

struct ReceiverWindowLayout {
    ReceiverUiRect content;
    ReceiverUiRect header;
    ReceiverUiRect phasePill;
    ReceiverUiRect card;
    ReceiverUiRect headline;
    ReceiverUiRect detail;
    ReceiverUiRect action;
    ReceiverUiRect inspector;
    ReceiverUiRect footer;
};

[[nodiscard]] ReceiverWindowLayout receiver_window_layout(
    int width,
    int height,
    unsigned dpi,
    bool diagnosticsVisible = false
) noexcept;

[[nodiscard]] ReceiverUiRect receiver_exit_rect(int width, int height, unsigned dpi) noexcept;
[[nodiscard]] int receiver_minimum_width(unsigned dpi) noexcept;
[[nodiscard]] int receiver_minimum_height(unsigned dpi) noexcept;

enum class ReceiverWindowMode { windowed, fullscreen };
enum class ReceiverWindowCommand { none, enterFullscreen, leaveFullscreen, closeWindow };

class ReceiverWindowModel final {
public:
    [[nodiscard]] ReceiverWindowCommand press_f11(
        ReceiverInputState input, bool inputReturnSupported = true) noexcept;
    [[nodiscard]] ReceiverWindowCommand press_escape() noexcept;
    [[nodiscard]] ReceiverWindowCommand activate_exit_affordance() noexcept;
    void update_exit_affordance(int x, int y, int width, int height, unsigned dpi = 96) noexcept;
    [[nodiscard]] bool hit_exit_affordance(int x, int y, int width, int height, unsigned dpi = 96) const noexcept;
    [[nodiscard]] ReceiverWindowCommand request_close() noexcept;
    [[nodiscard]] ReceiverWindowMode mode() const noexcept { return mode_; }
    [[nodiscard]] bool closing() const noexcept { return closing_; }
    [[nodiscard]] bool exit_affordance_visible() const noexcept {
        return exitAffordanceVisible_;
    }

private:
    ReceiverWindowMode mode_ = ReceiverWindowMode::windowed;
    bool closing_ = false;
    bool exitAffordanceVisible_ = false;
};

}  // namespace superconnect
