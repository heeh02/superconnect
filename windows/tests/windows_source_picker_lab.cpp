// Explicit, interactive Windows-only picker fixture. No sockets, monitor,
// desktop readback or automatic selection. Run only on a local QA desktop.
#include "win/windows_source_view.hpp"

#ifdef _WIN32
#include <atomic>
#include <chrono>
#include <cstdint>
#include <iostream>
#include <optional>
#include <string>
#include <thread>
#include <winrt/Windows.Foundation.h>
#include <winrt/Windows.Graphics.Capture.h>

namespace superconnect {
namespace {
using namespace std::chrono_literals;
using Clock = std::chrono::steady_clock;

struct Window {
    HWND handle = nullptr;
    ~Window() { close(); }
    void close() {
        if (handle) DestroyWindow(handle);
        handle = nullptr;
    }
};

bool owned_target(HWND window, const std::wstring& expected) {
    wchar_t text[128]{};
    DWORD process = 0;
    RECT bounds{};
    return window && IsWindowVisible(window) && !IsIconic(window)
        && GetWindowThreadProcessId(window, &process) == GetCurrentThreadId()
        && process == GetCurrentProcessId() && GetAncestor(window, GA_ROOT) == window
        && GetWindowTextW(window, text, 128) > 0 && text == expected
        && GetWindowRect(window, &bounds) && bounds.right - bounds.left == 641
        && bounds.bottom - bounds.top == 361;
}

bool is_own_pick(const WindowsSourceShareIntent& intent, HWND window, const std::wstring& title) {
    if (!intent.picked || intent.monitor.monitor != nullptr || !intent.target_valid()
        || intent.picked->size() != WindowsPickedSize{641, 361}
        || intent.monitor.width != 640 || intent.monitor.height != 360) return false;
    const auto item = intent.picked->item();
    return item && std::wstring_view(item.DisplayName().c_str()) == title && owned_target(window, title);
}

void animate(HWND target, unsigned tick) {
    if (!target) return;
    const auto dc = GetDC(target);
    if (!dc) return;
    const RECT rect{0, 0, 641, 361};
    SetDCBrushColor(dc, RGB(32, 80 + tick % 155, 130));
    FillRect(dc, &rect, static_cast<HBRUSH>(GetStockObject(DC_BRUSH)));
    ReleaseDC(target, dc);
}

constexpr UINT kOpen = WM_APP + 62;
constexpr UINT kConfirm = WM_APP + 63;
LRESULT CALLBACK fixture_proc(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp) {
    if (msg == WM_COMMAND && LOWORD(wp) == WindowsSourceView::pickerControl
        && HIWORD(wp) == BN_CLICKED && lp
        && reinterpret_cast<HWND>(lp) == GetDlgItem(hwnd, WindowsSourceView::pickerControl)) {
        PostMessageW(hwnd, kOpen, 0, 0);
        return 0;
    }
    if (msg == WM_COMMAND && LOWORD(wp) == WindowsSourceView::shareControl
        && HIWORD(wp) == BN_CLICKED && lp
        && reinterpret_cast<HWND>(lp) == GetDlgItem(hwnd, WindowsSourceView::shareControl)) {
        PostMessageW(hwnd, kConfirm, 0, 0);
        return 0;
    }
    return DefWindowProcW(hwnd, msg, wp, lp);
}

int trial(std::string_view mode) {
    GUID id{};
    wchar_t guid[40]{};
    if (FAILED(CoCreateGuid(&id)) || StringFromGUID2(id, guid, 40) != 39) return 1;
    const std::wstring title = std::wstring(L"Superconnect picker QA ") + guid;
    WNDCLASSW wc{};
    wc.lpfnWndProc = fixture_proc;
    wc.hInstance = GetModuleHandleW(nullptr);
    wc.lpszClassName = L"SuperconnectPickerFixturePage";
    wc.hbrBackground = reinterpret_cast<HBRUSH>(COLOR_WINDOW + 1);
    if (!RegisterClassW(&wc)) return 1;
    Window parent{CreateWindowExW(WS_EX_CONTROLPARENT, wc.lpszClassName, L"Superconnect picker controls",
        WS_OVERLAPPEDWINDOW | WS_VISIBLE | WS_CLIPCHILDREN, 40, 30, 600, 400,
        nullptr, nullptr, GetModuleHandleW(nullptr), nullptr)};
    Window target{CreateWindowExW(WS_EX_APPWINDOW, L"STATIC", title.c_str(),
        WS_POPUP | WS_VISIBLE | SS_CENTER, 200, 320, 641, 361,
        nullptr, nullptr, GetModuleHandleW(nullptr), nullptr)};
    if (!parent.handle || !owned_target(target.handle, title)) return 1;
    animate(target.handle, 1);
    if (GetForegroundWindow() == target.handle) SetForegroundWindow(parent.handle);
    UpdateWindow(parent.handle);
    WindowsSourceView view;
    std::optional<WindowsSourceShareIntent> shared;
    unsigned stops = 0;
    if (!view.create_controls(parent.handle, [&](auto intent) { shared = std::move(intent); },
                              [&] { ++stops; })) return 1;
    WindowsSourceRuntimeSnapshot snapshot;
    view.update_controls(snapshot, false);
    SetWindowTextW(GetDlgItem(parent.handle, WindowsSourceView::endpointControl), L"127.0.0.1");
    const auto share = GetDlgItem(parent.handle, WindowsSourceView::shareControl);
    const auto picker = GetDlgItem(parent.handle, WindowsSourceView::pickerControl);
    auto command = [&](int control) {
        const auto handled = view.handle_command(MAKEWPARAM(control, BN_CLICKED));
        view.update_controls(snapshot, false);
        return handled;
    };
    bool waitingForClick = false, openRequested = false;
    auto pump = [&] {
        MSG msg{};
        while (PeekMessageW(&msg, nullptr, 0, 0, PM_REMOVE)) {
            if (msg.hwnd == parent.handle && msg.message == kOpen) {
                openRequested = true;
            } else if (msg.hwnd == parent.handle && msg.message == WM_COMMAND
                && LOWORD(msg.wParam) == WindowsSourceView::pickerWake) {
                command(WindowsSourceView::pickerWake);
            } else if (msg.hwnd == parent.handle && msg.message == kConfirm && waitingForClick) {
                waitingForClick = false;
                command(WindowsSourceView::shareControl);
            } else {
                TranslateMessage(&msg);
                DispatchMessageW(&msg);
            }
        }
        std::this_thread::sleep_for(20ms);
    };
    std::cout << "PICKER_TARGET " << winrt::to_string(title) << std::endl;
    if (mode != "--picker-stop") {
        const auto until = Clock::now() + 60s;
        while (!openRequested && Clock::now() < until) pump();
        if (!openRequested) return 1;
    }
    std::cout << "PICKER_OWNER foreground=" << (GetForegroundWindow() == parent.handle) << std::endl;
    if (!command(WindowsSourceView::pickerControl) || IsWindowEnabled(share)
        || IsWindowEnabled(picker) || shared || stops || view.selected_intent()) {
        std::cerr << "FAIL system picker did not enter a pending state" << std::endl;
        return 1;
    }
    std::cout << "PICKER_PENDING noShare=1 noStop=1" << std::endl;
    if (mode == "--picker-stop") {
        if (!command(WindowsSourceView::stopControl)) return 1;
        const auto until = Clock::now() + 750ms;
        while (Clock::now() < until) pump();
    } else {
        const auto until = Clock::now() + 125s;
        while (Clock::now() < until && !IsWindowEnabled(picker)) pump();
    }
    if (!IsWindowEnabled(picker) || shared || stops) return 1;
    if (mode == "--picker-stop" || mode == "--picker-cancel") {
        if (view.selected_intent() || IsWindowEnabled(share)) return 1;
        wchar_t status[256]{};
        GetWindowTextW(GetDlgItem(parent.handle, WindowsSourceView::statusControl), status, 256);
        if (mode == "--picker-cancel" && std::wstring_view(status).find(L"已取消") == std::wstring_view::npos)
            return 1;
        view.destroy_controls();
        std::cout << "PASS cancelled=1 noShare=1 noStop=1" << std::endl;
        return 0;
    }
    const auto chosen = view.selected_intent();
    if (!chosen || !is_own_pick(*chosen, target.handle, title)) {
        wchar_t status[256]{};
        GetWindowTextW(GetDlgItem(parent.handle, WindowsSourceView::statusControl), status, 256);
        std::cerr << "FAIL unverified selection, no capture started. choice=" << chosen.has_value()
                  << " cancelled=" << (std::wstring_view(status).find(L"已取消") != std::wstring_view::npos)
                  << " unavailable=" << (std::wstring_view(status).find(L"无法") != std::wstring_view::npos)
                  << std::endl;
        return 1;
    }
    // The picker cannot auto-start. This independent Share action invokes
    // only this fixture's callback, never the network runtime.
    if (!IsWindowEnabled(share)) return 1;
    std::cout << "PICKER_SELECTED ownWindow=1 awaitingConnect=1 noShare=1" << std::endl;
    waitingForClick = true;
    const auto confirmDeadline = Clock::now() + 80s;
    while (Clock::now() < confirmDeadline && !shared && chosen->target_valid()) pump();
    if (!shared || shared->picked != chosen->picked || !is_own_pick(*shared, target.handle, title))
        return 1;
    std::atomic<unsigned> frames = 0, terminal = 0;
    std::atomic<bool> invalid = false;
    WindowsSourceCapture capture;
    if (!capture.start_picked(shared->picked, 17, [&](WindowsSourceFrame frame) {
            D3D11_TEXTURE2D_DESC desc{};
            if (frame.texture) frame.texture->GetDesc(&desc);
            if (frame.generation != 17 || frame.width != 640 || frame.height != 360
                || desc.Width != 640 || desc.Height != 360) invalid = true;
            ++frames;
        }, [&](auto generation) {
            if (generation != 17) invalid = true;
            ++terminal;
        })) return 1;
    const auto until = Clock::now() + 8s;
    unsigned tick = 0;
    while (Clock::now() < until && frames < 8 && !invalid && !terminal) {
        animate(target.handle, ++tick);
        pump();
    }
    if (frames < 8 || invalid || terminal) return 1;
    if (mode == "--picker-resize") {
        // Same encoded dimensions, different native geometry. Must terminate.
        if (!SetWindowPos(target.handle, nullptr, 0, 0, 640, 360,
            SWP_NOMOVE | SWP_NOACTIVATE | SWP_NOZORDER)) return 1;
    } else {
        target.close();
    }
    const auto closed = Clock::now() + 6s;
    while (Clock::now() < closed && !terminal) {
        animate(target.handle, ++tick);
        pump();
    }
    if (!capture.stop_and_drain() || terminal != 1 || invalid || capture.running()) return 1;
    const auto final = frames.load();
    for (int i = 0; i != 10; ++i) pump();
    view.destroy_controls();
    if (frames != final || terminal != 1 || shared->target_valid()) return 1;
    std::cout << "PASS chosen=owned-window raw=641x361 copied=640x360 frames=" << final
              << " terminal=1 running=0 noNetwork=1" << std::endl;
    return 0;
}
} // namespace

int windows_source_picker_lab(std::string_view mode) {
    const bool sta = mode == "--picker-close-sta";
    if (sta) mode = "--picker-close";
    if (mode != "--picker-stop" && mode != "--picker-cancel"
        && mode != "--picker-resize" && mode != "--picker-close") return 1;
    SetProcessDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2);
    if (FAILED(CoInitializeEx(nullptr, sta ? COINIT_APARTMENTTHREADED : COINIT_MULTITHREADED))) return 1;
    int result = 1;
    try { result = trial(mode); } catch (...) { std::cerr << "FAIL picker fixture exception\n"; }
    CoUninitialize();
    return result;
}
} // namespace superconnect
#endif
