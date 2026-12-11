#include "win/windows_receiver_view.hpp"
#include "presentation/receiver_content_geometry.hpp"

#ifdef _WIN32

#include "presentation/receiver_layout.hpp"
#include "win/windows_theme_tokens.generated.hpp"

#include <algorithm>
#include <cstdint>
#include <string>

namespace superconnect {
namespace {

COLORREF color_ref(std::uint32_t rgb) noexcept {
    return RGB((rgb >> 16U) & 0xFFU, (rgb >> 8U) & 0xFFU, rgb & 0xFFU);
}

RECT native(const ReceiverUiRect& value) noexcept {
    return {value.x, value.y, value.x + value.width, value.y + value.height};
}

int scaled(int logical, unsigned dpi) noexcept {
    return static_cast<int>((static_cast<unsigned long long>(logical)
                             * std::max(dpi, 96U)) / 96U);
}

HFONT font(unsigned dpi, int logicalSize, int weight) {
    return CreateFontW(
        -MulDiv(logicalSize, static_cast<int>(dpi), 72), 0, 0, 0, weight,
        FALSE, FALSE, FALSE, DEFAULT_CHARSET, OUT_DEFAULT_PRECIS,
        CLIP_DEFAULT_PRECIS, CLEARTYPE_QUALITY, DEFAULT_PITCH | FF_DONTCARE,
        L"Segoe UI"
    );
}

void draw_text(
    HDC dc,
    const wchar_t* value,
    const ReceiverUiRect& area,
    COLORREF color,
    HFONT selected,
    UINT format
) {
    RECT bounds = native(area);
    const auto previousFont = SelectObject(dc, selected);
    SetTextColor(dc, color);
    SetBkMode(dc, TRANSPARENT);
    DrawTextW(dc, value, -1, &bounds, format | DT_NOPREFIX);
    SelectObject(dc, previousFont);
}

void round_fill(HDC dc, const ReceiverUiRect& area, COLORREF fill, COLORREF outline, int radius) {
    const auto brush = CreateSolidBrush(fill);
    const auto pen = CreatePen(PS_SOLID, 1, outline);
    const auto previousBrush = SelectObject(dc, brush);
    const auto previousPen = SelectObject(dc, pen);
    RoundRect(dc, area.x, area.y, area.x + area.width, area.y + area.height, radius, radius);
    SelectObject(dc, previousPen);
    SelectObject(dc, previousBrush);
    DeleteObject(pen);
    DeleteObject(brush);
}

std::uint32_t tone_rgb(ReceiverPresentationTone tone) noexcept {
    switch (tone) {
    case ReceiverPresentationTone::neutral: return theme::neutralRgb;
    case ReceiverPresentationTone::waiting: return theme::waitingRgb;
    case ReceiverPresentationTone::busy: return theme::busyRgb;
    case ReceiverPresentationTone::success: return theme::successRgb;
    case ReceiverPresentationTone::failure: return theme::accentRgb;
    }
    return theme::neutralRgb;
}

std::wstring edition_label(const WindowsProductComposition& composition) {
    if (composition.edition
        == WindowsProductEdition::windowsLinuxDevelopmentInternal) {
        const auto& runtime = windows_product_runtime_composition();
        return L"Internal development · 127.0.0.1:"
            + std::to_wstring(runtime.receiverPort) + L" · view only";
    }
    return composition.internalTest
        ? L"Private G1 internal test · TCP receiver"
        : L"Standard · TCP receiver";
}

}  // namespace

void WindowsReceiverView::paint(
    HWND window,
    HDC dc,
    const RECT& bounds,
    const ReceiverPresentationSnapshot& snapshot,
    const std::optional<ReceiverSessionInspectorEvidence>& inspectorEvidence,
    const WindowsProductComposition& composition,
    bool receiverAuthorized,
    bool fullscreen,
    bool exitAffordanceVisible
) const {
    const int width = static_cast<int>(std::max<LONG>(1, bounds.right - bounds.left));
    const int height = static_cast<int>(std::max<LONG>(1, bounds.bottom - bounds.top));
    const unsigned dpi = GetDpiForWindow(window);
    const auto layout = receiver_window_layout(width, height, dpi, diagnosticsVisible_);
    const auto copy = receiver_presentation_copy(snapshot);
    const auto gui = project_windows_gui({
        .activationState = EmailActivationState::locked,
        .receiverPhase = snapshot.phase,
        .wirelessState = snapshot.listenerReady
            ? WindowsWirelessSetupState::listening
            : WindowsWirelessSetupState::unavailable,
        .receiverAuthorized = receiverAuthorized,
        .boundedPreviewAvailable = snapshot.shows_video(),
        .fullscreen = fullscreen,
        .pointerNearExitEdge = exitAffordanceVisible,
    });

    if (fullscreen) {
        if (!snapshot.shows_video()) {
            const auto canvas = CreateSolidBrush(color_ref(theme::videoBackdropRgb));
            FillRect(dc, &bounds, canvas);
            DeleteObject(canvas);
        }
        if (gui.edgeExitAffordanceVisible) {
            const ReceiverUiRect exitArea{
                width - scaled(220, dpi), 0, scaled(220, dpi), scaled(56, dpi)
            };
            round_fill(dc, exitArea, color_ref(theme::surfaceRgb),
                       color_ref(theme::outlineRgb), scaled(theme::radius, dpi));
            const auto exitFont = font(dpi, theme::bodySize, FW_SEMIBOLD);
            draw_text(dc, L"Exit full screen  ·  Esc", exitArea,
                      color_ref(theme::primaryTextRgb), exitFont,
                      DT_CENTER | DT_VCENTER | DT_SINGLELINE);
            DeleteObject(exitFont);
        }
        return;
    }

    // The native title retains actionable state; the video surface has no evidence overlay by default.
    if (snapshot.shows_video() && !diagnosticsVisible_) return;
    const auto titleFont = font(dpi, theme::headingSize, FW_SEMIBOLD);
    const auto headlineFont = font(dpi, theme::titleSize, FW_SEMIBOLD);
    const auto bodyFont = font(dpi, theme::bodySize, FW_NORMAL);
    const auto smallFont = font(dpi, theme::smallSize, FW_MEDIUM);

    if (!snapshot.shows_video()) {
        const auto canvas = CreateSolidBrush(color_ref(theme::canvasRgb));
        FillRect(dc, &bounds, canvas);
        DeleteObject(canvas);
        round_fill(dc, layout.card, color_ref(theme::surfaceRgb),
                   color_ref(theme::outlineRgb), scaled(theme::radiusLarge, dpi));
    }

    draw_text(dc, composition.productName, layout.header,
              color_ref(theme::primaryTextRgb), titleFont,
              DT_LEFT | DT_VCENTER | DT_SINGLELINE);
    ReceiverUiRect edition = layout.header;
    edition.y += scaled(30, dpi);
    edition.height = scaled(22, dpi);
    const auto label = edition_label(composition);
    draw_text(dc, label.c_str(), edition, color_ref(theme::secondaryTextRgb),
              smallFont, DT_LEFT | DT_VCENTER | DT_SINGLELINE);

    round_fill(dc, layout.phasePill, color_ref(theme::surfaceRgb),
               color_ref(tone_rgb(snapshot.tone)), scaled(theme::radius, dpi));
    draw_text(dc, copy.phase, layout.phasePill, color_ref(tone_rgb(snapshot.tone)),
              smallFont, DT_CENTER | DT_VCENTER | DT_SINGLELINE);

    if (!snapshot.shows_video()) {
        draw_text(dc, copy.headline, layout.headline, color_ref(theme::primaryTextRgb),
                  headlineFont, DT_LEFT | DT_VCENTER | DT_WORDBREAK);
        draw_text(dc, copy.detail, layout.detail, color_ref(theme::secondaryTextRgb),
                  bodyFont, DT_LEFT | DT_TOP | DT_WORDBREAK);
    }

    if (snapshot.can_begin_input()
        || snapshot.input == ReceiverInputState::arming
        || snapshot.input == ReceiverInputState::remote
        || snapshot.input == ReceiverInputState::releasing) {
        round_fill(dc, layout.action, color_ref(theme::accentRgb),
                   color_ref(theme::accentRgb), scaled(theme::radius, dpi));
        draw_text(dc, copy.action, layout.action, RGB(255, 255, 255), bodyFont,
                  DT_CENTER | DT_VCENTER | DT_SINGLELINE | DT_END_ELLIPSIS);
    } else if (!snapshot.shows_video()) {
        round_fill(dc, layout.action, color_ref(theme::sidebarRgb),
                   color_ref(theme::outlineRgb), scaled(theme::radius, dpi));
        const auto* action = gui.wirelessEntryAvailable
            ? windows_wireless_setup_copy(gui.wirelessState) : copy.action;
        draw_text(dc, action, layout.action, color_ref(theme::secondaryTextRgb),
                  bodyFont, DT_CENTER | DT_VCENTER | DT_SINGLELINE | DT_END_ELLIPSIS);
    }

    if (snapshot.shows_video()) {
        round_fill(dc, layout.footer, color_ref(theme::surfaceRgb),
                   color_ref(theme::outlineRgb), scaled(theme::radius, dpi));
    }
    draw_text(dc, copy.footer, layout.footer, color_ref(theme::tertiaryTextRgb),
              smallFont, DT_CENTER | DT_VCENTER | DT_SINGLELINE | DT_END_ELLIPSIS);

    if (diagnosticsVisible_) inspector_.paint(
        window, dc, layout.inspector,
        receiver_session_inspector_snapshot(snapshot, inspectorEvidence)
    );

    DeleteObject(smallFont);
    DeleteObject(bodyFont);
    DeleteObject(headlineFont);
    DeleteObject(titleFont);
}

bool WindowsReceiverView::hit_begin_input(
    HWND window,
    int x,
    int y,
    const ReceiverPresentationSnapshot& snapshot
) const noexcept {
    // The product caller checks WindowsVideoPipeline's actual Present(S_OK) geometry.
    // mediaProgress does not produce the separate mediaAnchorPresented snapshot fact.
    if (!snapshot.can_begin_input()) return false;
    RECT bounds{};
    GetClientRect(window, &bounds);
    if (snapshot.shows_video()) {
        return receiver_content_rect(snapshot.videoWidth, snapshot.videoHeight,
            bounds.right, bounds.bottom).contains(x, y);
    }
    const auto layout = receiver_window_layout(
        bounds.right - bounds.left, bounds.bottom - bounds.top, GetDpiForWindow(window)
    );
    return layout.action.contains(x, y);
}

}  // namespace superconnect

#endif
