#pragma once

#ifdef _WIN32

#include <windows.h>

namespace superconnect {

LRESULT CALLBACK windows_receiver_window_proc(
    HWND window,
    UINT message,
    WPARAM wParam,
    LPARAM lParam
);

}  // namespace superconnect

#endif
