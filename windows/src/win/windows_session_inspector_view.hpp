#pragma once

#ifdef _WIN32

#include "presentation/receiver_layout.hpp"
#include "presentation/receiver_session_inspector.hpp"

#include <windows.h>

namespace superconnect {

/// Stateless GDI projection for the warm, read-only session inspector inside the main window.
class WindowsSessionInspectorView final {
public:
    void paint(
        HWND window,
        HDC dc,
        const ReceiverUiRect& area,
        const ReceiverSessionInspectorSnapshot& snapshot
    ) const;
};

}  // namespace superconnect

#endif
