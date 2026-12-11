#pragma once

#ifdef _WIN32

#include "presentation/receiver_presentation.hpp"
#include "presentation/receiver_session_inspector.hpp"
#include "product/windows_product_composition.hpp"
#include "win/windows_gui_projection.hpp"
#include "win/windows_session_inspector_view.hpp"

#include <windows.h>

#include <optional>

namespace superconnect {

/// Stateless Win32 renderer. It consumes typed presentation snapshots and shared generated theme
/// tokens; it never infers runtime state from display strings.
class WindowsReceiverView final {
public:
    void toggle_diagnostics() noexcept { diagnosticsVisible_ = !diagnosticsVisible_; }
    [[nodiscard]] bool diagnostics_visible() const noexcept { return diagnosticsVisible_; }
    void paint(
        HWND window,
        HDC dc,
        const RECT& bounds,
        const ReceiverPresentationSnapshot& snapshot,
        const std::optional<ReceiverSessionInspectorEvidence>& inspectorEvidence,
        const WindowsProductComposition& composition,
        bool receiverAuthorized,
        bool fullscreen,
        bool exitAffordanceVisible
    ) const;

    [[nodiscard]] bool hit_begin_input(
        HWND window,
        int x,
        int y,
        const ReceiverPresentationSnapshot& snapshot
    ) const noexcept;

private:
    bool diagnosticsVisible_ = false;
    WindowsSessionInspectorView inspector_;
};

}  // namespace superconnect

#endif
