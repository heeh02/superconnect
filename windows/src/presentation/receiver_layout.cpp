#include "presentation/receiver_layout.hpp"

#include "presentation/receiver_presentation.hpp"

#include <algorithm>

namespace superconnect {
namespace {

int scaled(int value, unsigned dpi) noexcept {
    return static_cast<int>((static_cast<unsigned long long>(value) * std::max(dpi, 96U)) / 96U);
}

}  // namespace

int receiver_minimum_width(unsigned dpi) noexcept {
    return scaled(760, dpi);
}

int receiver_minimum_height(unsigned dpi) noexcept {
    return scaled(520, dpi);
}

ReceiverWindowLayout receiver_window_layout(
    int width, int height, unsigned dpi, bool diagnosticsVisible) noexcept {
    width = std::max(width, 1);
    height = std::max(height, 1);
    const int padding = std::min(scaled(32, dpi), std::max(8, width / 12));
    const int gap = scaled(16, dpi);
    const int headerHeight = scaled(54, dpi);
    const int footerHeight = scaled(34, dpi);
    const int available = std::max(1, width - padding * 2);
    const int headerY = padding;
    const int workspaceTop = headerY + headerHeight + gap;
    const int footerY = std::max(0, height - padding - footerHeight);
    const int workspaceBottom = std::max(workspaceTop + 1, footerY - gap);
    const int workspaceHeight = std::max(1, workspaceBottom - workspaceTop);
    const bool sideBySide = available >= scaled(1040, dpi)
        && workspaceHeight >= scaled(280, dpi);

    ReceiverUiRect card;
    ReceiverUiRect inspector;
    if (!diagnosticsVisible) {
        const int panelWidth = std::min(available, scaled(760, dpi));
        card = {(width - panelWidth) / 2, workspaceTop, panelWidth, workspaceHeight};
    } else if (sideBySide) {
        const int combinedWidth = std::min(available, scaled(1160, dpi));
        const int inspectorWidth = std::clamp(
            combinedWidth / 3, scaled(320, dpi), scaled(420, dpi)
        );
        const int cardWidth = std::max(1, combinedWidth - inspectorWidth - gap);
        const int panelHeight = std::min(workspaceHeight, scaled(420, dpi));
        const int originX = (width - combinedWidth) / 2;
        const int originY = workspaceTop + (workspaceHeight - panelHeight) / 2;
        card = {originX, originY, cardWidth, panelHeight};
        inspector = {originX + cardWidth + gap, originY, inspectorWidth, panelHeight};
    } else {
        const int panelWidth = std::min(available, scaled(760, dpi));
        const int originX = (width - panelWidth) / 2;
        int inspectorHeight = std::clamp(
            workspaceHeight * 45 / 100, scaled(136, dpi), scaled(280, dpi)
        );
        inspectorHeight = std::min(inspectorHeight, std::max(1, workspaceHeight - gap - 1));
        const int cardHeight = std::max(1, workspaceHeight - gap - inspectorHeight);
        card = {originX, workspaceTop, panelWidth, cardHeight};
        inspector = {originX, workspaceTop + cardHeight + gap,
                     panelWidth, inspectorHeight};
    }

    const int inner = std::min(scaled(28, dpi), std::max(scaled(10, dpi), card.height / 10));
    const int innerGap = std::min(gap, std::max(scaled(6, dpi), card.height / 18));
    const int actionHeight = std::min(
        scaled(48, dpi), std::max(scaled(36, dpi), card.height / 4)
    );
    const int headlineHeight = std::min(
        scaled(54, dpi), std::max(scaled(32, dpi), card.height / 4)
    );
    const int actionY = card.y + card.height - inner - actionHeight;
    const int detailY = card.y + inner + headlineHeight + innerGap;
    const int detailHeight = std::max(1, actionY - innerGap - detailY);

    return {
        .content = {0, 0, width, height},
        .header = {padding, headerY, available, headerHeight},
        .phasePill = {width - padding - scaled(160, dpi), headerY + scaled(8, dpi),
                      scaled(160, dpi), scaled(36, dpi)},
        .card = card,
        .headline = {card.x + inner, card.y + inner,
                     std::max(1, card.width - inner * 2), headlineHeight},
        .detail = {card.x + inner, detailY,
                   std::max(1, card.width - inner * 2), detailHeight},
        .action = {card.x + inner, actionY,
                   std::max(1, card.width - inner * 2), actionHeight},
        .inspector = inspector,
        .footer = {padding, footerY, available, footerHeight},
    };
}

ReceiverWindowCommand ReceiverWindowModel::press_f11(
    ReceiverInputState input, bool inputReturnSupported
) noexcept {
    // A view-only receiver has no input host. Unavailable on an input-capable
    // receiver is a different state: local ownership has not been established.
    const auto required = inputReturnSupported
        ? ReceiverInputState::local : ReceiverInputState::unavailable;
    if (closing_ || input != required) return ReceiverWindowCommand::none;
    if (mode_ == ReceiverWindowMode::windowed) {
        mode_ = ReceiverWindowMode::fullscreen;
        exitAffordanceVisible_ = false;
        return ReceiverWindowCommand::enterFullscreen;
    }
    mode_ = ReceiverWindowMode::windowed;
    exitAffordanceVisible_ = false;
    return ReceiverWindowCommand::leaveFullscreen;
}

ReceiverWindowCommand ReceiverWindowModel::press_escape() noexcept {
    if (closing_ || mode_ != ReceiverWindowMode::fullscreen) return ReceiverWindowCommand::none;
    return activate_exit_affordance();
}

ReceiverWindowCommand ReceiverWindowModel::activate_exit_affordance() noexcept {
    if (closing_ || mode_ != ReceiverWindowMode::fullscreen) return ReceiverWindowCommand::none;
    mode_ = ReceiverWindowMode::windowed;
    exitAffordanceVisible_ = false;
    return ReceiverWindowCommand::leaveFullscreen;
}

ReceiverUiRect receiver_exit_rect(int width, int height, unsigned dpi) noexcept {
    if (width <= 0 || height <= 0) return {};
    const int buttonWidth = std::min(width, scaled(220, dpi));
    return {width - buttonWidth, 0, buttonWidth, std::min(height, scaled(56, dpi))};
}

void ReceiverWindowModel::update_exit_affordance(
    int x, int y, int width, int height, unsigned dpi
) noexcept {
    if (mode_ != ReceiverWindowMode::fullscreen || closing_ || width <= 0 || height <= 0) {
        exitAffordanceVisible_ = false;
        return;
    }
    const int edge = scaled(28, dpi);
    // Keep the target visible as the pointer leaves the edge to click it.
    exitAffordanceVisible_ = x >= 0 && y >= 0 && x < width && y < height
        && (x < edge || y < edge || x >= width - edge || y >= height - edge
            || hit_exit_affordance(x, y, width, height, dpi));
}

bool ReceiverWindowModel::hit_exit_affordance(
    int x,
    int y,
    int width,
    int height,
    unsigned dpi
) const noexcept {
    return exitAffordanceVisible_ && mode_ == ReceiverWindowMode::fullscreen
        && receiver_exit_rect(width, height, dpi).contains(x, y);
}

ReceiverWindowCommand ReceiverWindowModel::request_close() noexcept {
    if (closing_) return ReceiverWindowCommand::none;
    closing_ = true;
    exitAffordanceVisible_ = false;
    return ReceiverWindowCommand::closeWindow;
}

}  // namespace superconnect
