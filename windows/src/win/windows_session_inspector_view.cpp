#include "win/windows_session_inspector_view.hpp"

#ifdef _WIN32

#include "win/windows_theme_tokens.generated.hpp"

#include <algorithm>
#include <array>
#include <cstdint>
#include <string>

namespace superconnect {
namespace {

COLORREF color_ref(std::uint32_t rgb) noexcept {
    return RGB((rgb >> 16U) & 0xFFU, (rgb >> 8U) & 0xFFU, rgb & 0xFFU);
}

int scaled(int value, unsigned dpi) noexcept {
    return static_cast<int>((static_cast<unsigned long long>(value)
                             * std::max(dpi, 96U)) / 96U);
}

RECT native(const ReceiverUiRect& value) noexcept {
    return {value.x, value.y, value.x + value.width, value.y + value.height};
}

HFONT font(unsigned dpi, int logicalSize, int weight) {
    return CreateFontW(
        -MulDiv(logicalSize, static_cast<int>(dpi), 72), 0, 0, 0, weight,
        FALSE, FALSE, FALSE, DEFAULT_CHARSET, OUT_DEFAULT_PRECIS,
        CLIP_DEFAULT_PRECIS, CLEARTYPE_QUALITY, DEFAULT_PITCH | FF_DONTCARE,
        L"Microsoft YaHei UI"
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
    const auto previous = SelectObject(dc, selected);
    SetTextColor(dc, color);
    SetBkMode(dc, TRANSPARENT);
    DrawTextW(dc, value, -1, &bounds, format | DT_NOPREFIX);
    SelectObject(dc, previous);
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

std::wstring count_text(const wchar_t* label, std::uint64_t value, bool available) {
    return std::wstring(label) + L"\n"
        + (available ? std::to_wstring(value) : std::wstring(L"—"));
}

}  // namespace

void WindowsSessionInspectorView::paint(
    HWND window,
    HDC dc,
    const ReceiverUiRect& area,
    const ReceiverSessionInspectorSnapshot& snapshot
) const {
    if (area.width <= 0 || area.height <= 0) return;
    const unsigned dpi = GetDpiForWindow(window);
    const auto copy = receiver_session_inspector_copy(snapshot);
    const int padding = std::min(
        scaled(18, dpi), std::max(scaled(8, dpi), area.height / 14)
    );
    const int gap = std::min(scaled(8, dpi), std::max(3, area.height / 48));
    const int titleHeight = std::min(scaled(28, dpi), std::max(20, area.height / 7));
    const int metricsHeight = std::min(
        scaled(62, dpi), std::max(scaled(38, dpi), area.height / 4)
    );
    const int metricsY = area.y + area.height - padding - metricsHeight;
    const int infoTop = area.y + padding + titleHeight + gap;
    const int infoHeight = std::max(1, metricsY - gap - infoTop);
    const int lineHeight = std::max(1, infoHeight / 3);

    round_fill(dc, area, color_ref(theme::surfaceRgb), color_ref(theme::outlineRgb),
               scaled(theme::radiusLarge, dpi));
    const auto titleFont = font(dpi, theme::headingSize, FW_SEMIBOLD);
    const auto bodyFont = font(dpi, theme::smallSize, FW_MEDIUM);
    const auto metricFont = font(dpi, theme::captionSize, FW_SEMIBOLD);
    ReceiverUiRect title{area.x + padding, area.y + padding,
                         std::max(1, area.width - padding * 2), titleHeight};
    draw_text(dc, copy.title, title, color_ref(theme::primaryTextRgb), titleFont,
              DT_LEFT | DT_VCENTER | DT_SINGLELINE | DT_END_ELLIPSIS);

    const std::array<std::wstring, 3> info{
        std::wstring(L"当前阶段 · ") + copy.phase,
        std::wstring(L"自动动作 · ") + copy.automaticAction,
        std::wstring(copy.bottleneck) + L" · " + copy.evidence,
    };
    for (std::size_t index = 0; index < info.size(); ++index) {
        ReceiverUiRect line{area.x + padding,
                            infoTop + static_cast<int>(index) * lineHeight,
                            std::max(1, area.width - padding * 2), lineHeight};
        draw_text(dc, info[index].c_str(), line,
                  index == 2 ? color_ref(theme::accentRgb)
                             : color_ref(theme::secondaryTextRgb),
                  bodyFont, DT_LEFT | DT_VCENTER | DT_SINGLELINE | DT_END_ELLIPSIS);
    }

    const int metricsWidth = std::max(1, area.width - padding * 2);
    const int columnWidth = std::max(1, metricsWidth / 5);
    const std::array<std::wstring, 5> metrics{
        count_text(L"接收完整", snapshot.receiverComplete, snapshot.evidenceAvailable),
        count_text(L"解码提交", snapshot.decoderSubmitted, snapshot.evidenceAvailable),
        count_text(L"解码输出", snapshot.decoderOutput, snapshot.evidenceAvailable),
        count_text(L"渲染调用", snapshot.renderCalled, snapshot.evidenceAvailable),
        std::wstring(L"屏幕呈现\n") + copy.presented,
    };
    for (std::size_t index = 0; index < metrics.size(); ++index) {
        const int x = area.x + padding + static_cast<int>(index) * columnWidth;
        const int right = index + 1 == metrics.size()
            ? area.x + area.width - padding : x + columnWidth;
        ReceiverUiRect cell{x, metricsY, std::max(1, right - x), metricsHeight};
        draw_text(dc, metrics[index].c_str(), cell,
                  index + 1 == metrics.size()
                      ? color_ref(theme::tertiaryTextRgb)
                      : color_ref(theme::primaryTextRgb),
                  metricFont, DT_CENTER | DT_VCENTER | DT_WORDBREAK | DT_END_ELLIPSIS);
    }

    DeleteObject(metricFont);
    DeleteObject(bodyFont);
    DeleteObject(titleFont);
}

}  // namespace superconnect

#endif
