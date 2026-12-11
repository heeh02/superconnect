#ifdef _WIN32

#include "product/windows_product_composition.hpp"
#include "win/windows_commercial_composition.hpp"
#include "win/windows_core_abi_observer.hpp"
#include "win/windows_product_admission.hpp"
#include "win/windows_receiver_window.hpp"
#include "win/windows_single_instance.hpp"
#include "win/windows_theme_tokens.generated.hpp"

#include <objbase.h>
#include <windows.h>

#include <atomic>
#include "win/windows_window_controller.hpp"
#include <cstdint>
#include <string_view>

namespace {

constexpr UINT kCommercialChangedMessage = WM_APP + 5;
std::atomic<HWND> gProductWindow{nullptr};

COLORREF color_ref(std::uint32_t rgb) noexcept {
    return RGB((rgb >> 16U) & 0xFFU, (rgb >> 8U) & 0xFFU, rgb & 0xFFU);
}

}  // namespace

int WINAPI wWinMain(HINSTANCE instance, HINSTANCE, PWSTR, int showCommand) {
    if (const auto observed = superconnect::observe_core_abi_if_requested_v1(); observed) {
        return *observed;
    }
    SetProcessDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2);
    CoInitializeEx(nullptr, COINIT_MULTITHREADED);
    const auto& composition = superconnect::windows_product_composition();
    superconnect::WindowsCommercialComposition* commercial = nullptr;
    if (superconnect::windows_product_uses_commercial_authorization()) {
        commercial = &superconnect::windows_commercial_composition();
    }
    const auto startupArguments = superconnect::windows_command_line_arguments();
    if (!startupArguments) {
        CoUninitialize();
        return 1;
    }
    const std::wstring_view checkoutCallback = startupArguments->hasCheckoutCallback
        ? std::wstring_view(startupArguments->checkoutCallback)
        : std::wstring_view{};
    if (commercial != nullptr) {
        commercial->set_state_changed([] {
            if (const HWND window = gProductWindow.load(); window != nullptr) {
                PostMessageW(window, kCommercialChangedMessage, 0, 0);
            }
        });
    }
    const auto& runtimeComposition = superconnect::windows_product_runtime_composition();
    if (runtimeComposition.singleInstanceMutexName == nullptr) {
        CoUninitialize();
        return 1;
    }
    superconnect::WindowsSingleInstance singleInstance;
    const auto singletonResult = singleInstance.acquire_or_forward(
        composition.windowClassName, checkoutCallback,
        runtimeComposition.singleInstanceMutexName);
    if (singletonResult == superconnect::WindowsSingleInstance::StartResult::forwarded
        || singletonResult == superconnect::WindowsSingleInstance::StartResult::alreadyRunning) {
        CoUninitialize();
        return 0;
    }
    if (singletonResult != superconnect::WindowsSingleInstance::StartResult::primary) {
        CoUninitialize();
        return 1;
    }
    if (startupArguments->hasCheckoutCallback
        && (commercial == nullptr
            || !commercial->consume_checkout_callback_wide(checkoutCallback))) {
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
        WS_EX_CONTROLPARENT, composition.windowClassName, composition.productName, WS_OVERLAPPEDWINDOW,
        CW_USEDEFAULT, CW_USEDEFAULT, 960, 680,
        nullptr, nullptr, instance, nullptr
    );
    if (window == nullptr) {
        UnregisterClassW(composition.windowClassName, instance);
        if (canvas != nullptr) DeleteObject(canvas);
        CoUninitialize();
        return 1;
    }
    gProductWindow.store(window);
    RECT initial{0,0,MulDiv(960,GetDpiForWindow(window),96),MulDiv(680,GetDpiForWindow(window),96)};
    AdjustWindowRectExForDpi(&initial,WS_OVERLAPPEDWINDOW,FALSE,WS_EX_CONTROLPARENT,GetDpiForWindow(window));
    SetWindowPos(window,nullptr,0,0,initial.right-initial.left,initial.bottom-initial.top,SWP_NOMOVE|SWP_NOZORDER);
    ShowWindow(window, showCommand);

    MSG message{};
    while (GetMessageW(&message, nullptr, 0, 0) > 0) {
        const HWND root=GetAncestor(message.hwnd,GA_ROOT);
        if (message.message==WM_KEYDOWN && (message.wParam==VK_F8 || message.wParam==VK_F11 || message.wParam==VK_F12)) {
            SendMessageW(root,WM_KEYDOWN,message.wParam,message.lParam); continue;
        }
        if (message.message==WM_KEYDOWN && message.wParam==VK_RETURN) {
            wchar_t name[32]{}; GetClassNameW(message.hwnd,name,32);
            if (std::wstring_view(name)==L"Button") { SendMessageW(message.hwnd,BM_CLICK,0,0); continue; }
        }
        if (root && IsDialogMessageW(root,&message)) continue;
        TranslateMessage(&message);
        DispatchMessageW(&message);
    }
    gProductWindow.store(nullptr);
    if (commercial != nullptr) commercial->shutdown();
    UnregisterClassW(composition.windowClassName, instance);
    if (canvas != nullptr) DeleteObject(canvas);
    CoUninitialize();
    return static_cast<int>(message.wParam);
}

#endif
