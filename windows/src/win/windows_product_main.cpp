#ifdef _WIN32

#include "product/windows_product_composition.hpp"
#include "win/windows_core_abi_observer.hpp"
#include "win/windows_product_admission.hpp"
#include "win/windows_receiver_window.hpp"
#include "win/windows_single_instance.hpp"
#include "win/windows_theme_tokens.generated.hpp"

#include <objbase.h>
#include <windows.h>

#include <algorithm>
#include <cstdint>
#include <string_view>

namespace {

COLORREF color_ref(std::uint32_t rgb) noexcept {
    return RGB((rgb >> 16U) & 0xFFU, (rgb >> 8U) & 0xFFU, rgb & 0xFFU);
}

}  // namespace

int WINAPI wWinMain(HINSTANCE instance, HINSTANCE, PWSTR arguments, int showCommand) {
    if (const auto observed = superconnect::observe_core_abi_if_requested_v1(); observed) {
        return *observed;
    }
    if ((arguments && *arguments != L'\0') || !superconnect::windows_product_profile_valid()) {
        return 1;
    }
    SetProcessDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2);
    CoInitializeEx(nullptr, COINIT_MULTITHREADED);
    const auto& composition = superconnect::windows_product_composition();
    const auto& runtimeComposition = superconnect::windows_product_runtime_composition();
    superconnect::WindowsSingleInstance singleInstance;
    const auto singletonResult = singleInstance.acquire(runtimeComposition.singleInstanceMutexName);
    if (singletonResult == superconnect::WindowsSingleInstance::StartResult::alreadyRunning) {
        CoUninitialize();
        return 0;
    }
    if (singletonResult != superconnect::WindowsSingleInstance::StartResult::primary) {
        CoUninitialize();
        return 1;
    }

    const HBRUSH canvas = CreateSolidBrush(color_ref(superconnect::theme::canvasRgb));
    WNDCLASSW wc{};
    wc.lpfnWndProc = superconnect::windows_receiver_window_proc;
    wc.hInstance = instance;
    wc.lpszClassName = composition.windowClassName;
    wc.hCursor = LoadCursorW(nullptr, IDC_ARROW);
    wc.hbrBackground = canvas != nullptr
        ? canvas : reinterpret_cast<HBRUSH>(COLOR_WINDOW + 1);
    if (RegisterClassW(&wc) == 0) {
        if (canvas != nullptr) DeleteObject(canvas);
        CoUninitialize();
        return 1;
    }

    HWND window = CreateWindowExW(
        WS_EX_CONTROLPARENT, composition.windowClassName, composition.productName, WS_OVERLAPPEDWINDOW | WS_CLIPCHILDREN,
        CW_USEDEFAULT, CW_USEDEFAULT, 960, 680,
        nullptr, nullptr, instance, nullptr
    );
    if (window == nullptr) {
        UnregisterClassW(composition.windowClassName, instance);
        if (canvas != nullptr) DeleteObject(canvas);
        CoUninitialize();
        return 1;
    }
    const auto dpi = GetDpiForWindow(window);
    RECT initial{0, 0, MulDiv(960, dpi, 96), MulDiv(680, dpi, 96)};
    AdjustWindowRectExForDpi(&initial, WS_OVERLAPPEDWINDOW, FALSE, WS_EX_CONTROLPARENT, dpi);
    LONG width = initial.right - initial.left, height = initial.bottom - initial.top;
    RECT origin{};
    MONITORINFO monitor{sizeof(MONITORINFO)};
    if (GetWindowRect(window, &origin)
        && GetMonitorInfoW(MonitorFromWindow(window, MONITOR_DEFAULTTONEAREST), &monitor)) {
        // Preserve the system's cascading placement when it fits. A high-DPI
        // startup should not put actionable controls behind the taskbar.
        const auto& work = monitor.rcWork;
        width = std::min(width, work.right - work.left);
        height = std::min(height, work.bottom - work.top);
        origin.left = std::clamp(origin.left, work.left, work.right - width);
        origin.top = std::clamp(origin.top, work.top, work.bottom - height);
        SetWindowPos(window, nullptr, origin.left, origin.top, width, height,
                     SWP_NOZORDER | SWP_NOACTIVATE);
    } else {
        SetWindowPos(window, nullptr, 0, 0, width, height, SWP_NOMOVE | SWP_NOZORDER);
    }
    ShowWindow(window, showCommand);

    MSG message{};
    while (GetMessageW(&message, nullptr, 0, 0) > 0) {
        const HWND root=GetAncestor(message.hwnd,GA_ROOT);
        if (message.message==WM_KEYDOWN && (message.wParam==VK_F8 || message.wParam==VK_F11 || message.wParam==VK_F12)) {
            SendMessageW(root,WM_KEYDOWN,message.wParam,message.lParam); continue;
        }
        // Dialog navigation consumes Escape as IDCANCEL. Route it to the mirror
        // first, while keeping native combo boxes and pairing dialogs untouched.
        if (message.message == WM_KEYDOWN && message.wParam == VK_ESCAPE && root) {
            wchar_t name[64]{};
            GetClassNameW(root, name, 64);
            if (std::wstring_view(name) == L"SuperconnectMirrorWindow") {
                SendMessageW(root, WM_KEYDOWN, message.wParam, message.lParam);
                continue;
            }
        }
        if (message.message==WM_KEYDOWN && message.wParam==VK_RETURN) {
            wchar_t name[32]{}; GetClassNameW(message.hwnd,name,32);
            if (std::wstring_view(name)==L"Button") { SendMessageW(message.hwnd,BM_CLICK,0,0); continue; }
        }
        if (root && IsDialogMessageW(root,&message)) continue;
        TranslateMessage(&message);
        DispatchMessageW(&message);
    }
    UnregisterClassW(composition.windowClassName, instance);
    if (canvas != nullptr) DeleteObject(canvas);
    CoUninitialize();
    return static_cast<int>(message.wParam);
}

#endif
