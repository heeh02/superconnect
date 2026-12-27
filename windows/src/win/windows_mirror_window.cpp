#include "win/windows_mirror_window.hpp"
#ifdef _WIN32
#include "win/windows_gui_projection.hpp"
#include "win/windows_theme_tokens.generated.hpp"
#include "win/windows_product_copy.hpp"
#include "product/windows_product_composition.hpp"
#include <windowsx.h>

namespace superconnect {
namespace { constexpr int kControl=6200, kFullscreen=6201, kStop=6202, kDiagnostics=6203, kReason=6204; }
bool WindowsMirrorWindow::create(Runtime runtime, std::function<void()> stop) {
    runtime_ = std::move(runtime); stop_ = std::move(stop);
    WNDCLASSW wc{}; wc.lpfnWndProc=proc; wc.hInstance=GetModuleHandleW(nullptr);
    wc.lpszClassName=L"SuperconnectMirrorWindow"; wc.hCursor=LoadCursorW(nullptr, IDC_ARROW);
    RegisterClassW(&wc);
    menu_=CreateMenu();
    AppendMenuW(menu_, MF_STRING, kControl, L"控制此设备 (F8)");
    AppendMenuW(menu_, MF_STRING, kFullscreen, windows_product_copy(receiver_display::copyKeyFullscreen));
    AppendMenuW(menu_, MF_STRING, kReason, L"控制说明");
    AppendMenuW(menu_, MF_STRING, kDiagnostics, L"诊断 (F12)");
    AppendMenuW(menu_, MF_STRING, kStop, windows_product_copy(receiver_display::copyKeyDisconnect));
    window_=CreateWindowExW(0,wc.lpszClassName,L"镜像 · 等待画面",WS_OVERLAPPEDWINDOW,
        CW_USEDEFAULT,CW_USEDEFAULT,360,680,nullptr,menu_,wc.hInstance,this);
    if (!window_) return false;
    publishedWindow_.store(window_); phone_.install_menu(window_);
    // Initial empty phone-shaped surface is only window geometry, never a media/presentation fact.
    controller_.media_configured(window_,360,640);
    return true;
}
void WindowsMirrorWindow::destroy() {
    publishedWindow_.store(nullptr);
    if (window_) DestroyWindow(window_);
    window_=nullptr; menu_=nullptr; title_.clear();
}
bool WindowsMirrorWindow::active() const {
    if (!runtime_) return false;
    const auto r=runtime_(); return r.server && r.server->connected();
}
void WindowsMirrorWindow::show() {
    if (!window_) return;
    suppressShow_=false; ShowWindow(window_, SW_SHOWNORMAL); SetForegroundWindow(window_); SetFocus(window_);
    refresh();
}
void WindowsMirrorWindow::stop_and_hide() {
    if (!window_) return;
    const auto r=runtime_();
    if (r.inputHost) r.inputHost->release("mirror_closed");
    suppressShow_=true;
    if(controller_.model().mode()==ReceiverWindowMode::fullscreen) fullscreen(true);
    ShowWindow(window_, SW_HIDE);
    if (stop_) stop_();
}
void WindowsMirrorWindow::fullscreen(bool exit) {
    auto r=runtime_();
    if (r.inputHost) r.inputHost->release("fullscreen_changed");
    if (!exit && (!r.presentation || !r.presentation->available())) return;
    auto command = exit ? controller_.model().press_escape()
        : controller_.model().press_f11(r.presentation->snapshot().input,
                                        windows_product_composition().supportsInputReturn);
    if (command==ReceiverWindowCommand::none) return;
    SetMenu(window_, command==ReceiverWindowCommand::enterFullscreen ? nullptr : menu_);
    controller_.apply(window_,command); refresh();
}
void WindowsMirrorWindow::refresh() {
    if (!window_ || !runtime_) return;
    auto r=runtime_(); if (!r.presentation) return;
    const auto snapshot=r.presentation->snapshot();
    if(snapshot.generation!=0 && snapshot.generation!=sessionGeneration_) {
        sessionGeneration_=snapshot.generation;
        suppressShow_=false;
    }
    if (snapshot.videoWidth && snapshot.videoHeight) {
        controller_.media_configured(window_,snapshot.videoWidth,snapshot.videoHeight);
        // A progress update must not restore a minimized or maximized window.
        if (!suppressShow_ && snapshot.shows_video() && !IsWindowVisible(window_))
            ShowWindow(window_, SW_SHOWNOACTIVATE);
    }
    const bool windowed=controller_.model().mode()==ReceiverWindowMode::windowed;
    const auto facts=windows_phone_control_facts(window_,r,windowed);
    phone_.handle_message(window_,WM_NULL,0,0,facts,r.inputHost.get());
    const wchar_t* reason = !facts.peer.ready ? L"等待对端开始投屏"
        : !facts.peer.phone_authorized() ? windows_product_copy(receiver_display::copyKeyPeerNotReady)
        : !facts.geometryRevision ? L"仅查看 · 正在等待有效画面"
        : !facts.focused ? L"仅查看 · 点击镜像后可开启控制"
        : phone_.opted_in() ? windows_product_copy(receiver_display::copyKeyActive) : windows_product_copy(receiver_display::copyKeyAvailable);
    std::wstring title = snapshot.shows_video() ? L"镜像 · 正在投屏 · " : L"镜像 · ";
    title += reason;
    if (title != title_) {
        title_ = std::move(title);
        SetWindowTextW(window_,title_.c_str());
    }
    EnableMenuItem(menu_,kControl,MF_BYCOMMAND | (facts.peer.phone_authorized() && facts.geometryRevision
        && windowed && facts.focused ? MF_ENABLED : MF_GRAYED));
    CheckMenuItem(menu_,kControl,MF_BYCOMMAND | (phone_.opted_in()?MF_CHECKED:MF_UNCHECKED));
    InvalidateRect(window_,nullptr,!snapshot.shows_video());
}
LRESULT CALLBACK WindowsMirrorWindow::proc(HWND window,UINT msg,WPARAM wp,LPARAM lp) {
    auto* self=reinterpret_cast<WindowsMirrorWindow*>(GetWindowLongPtrW(window,GWLP_USERDATA));
    if (msg==WM_NCCREATE) {
        self=static_cast<WindowsMirrorWindow*>(reinterpret_cast<CREATESTRUCTW*>(lp)->lpCreateParams);
        self->window_=window; SetWindowLongPtrW(window,GWLP_USERDATA,reinterpret_cast<LONG_PTR>(self));
    }
    return self ? self->message(msg,wp,lp) : DefWindowProcW(window,msg,wp,lp);
}
LRESULT WindowsMirrorWindow::message(UINT msg,WPARAM wp,LPARAM lp) {
    if (!runtime_) return DefWindowProcW(window_,msg,wp,lp);
    if (msg==WM_LBUTTONDOWN) SetFocus(window_);
    auto r=runtime_();
    const bool windowed=controller_.model().mode()==ReceiverWindowMode::windowed;
    if (phone_.handle_message(window_,msg,wp,lp,windows_phone_control_facts(window_,r,windowed),r.inputHost.get())) {
        if(msg==WM_KEYDOWN || msg==WM_SYSCOMMAND) refresh();
        return 0;
    }
    switch(msg) {
    case WM_COMMAND:
        switch(LOWORD(wp)) {
        case kControl: SendMessageW(window_,WM_KEYDOWN,VK_F8,0); refresh(); return 0;
        case kFullscreen: fullscreen(false); return 0;
        case kStop: stop_and_hide(); return 0;
        case kDiagnostics: view_.toggle_diagnostics(); refresh(); return 0;
        case kReason:
            MessageBoxW(window_,L"控制默认关闭。只有对端在本次会话中允许控制并提供系统注入服务、画面已呈现且镜像聚焦时，才能按 F8 开启。\n\nStreaming 仅说明画面状态，不代表控制已开启。",L"控制说明",MB_OK|MB_ICONINFORMATION);
            return 0;
        } break;
    case WM_KEYDOWN:
        if(wp==VK_ESCAPE && !windowed) { fullscreen(true); return 0; }
        if(wp==VK_F11) { fullscreen(false); return 0; }
        if(wp==VK_F12) { view_.toggle_diagnostics(); refresh(); return 0; }
        break;
    case WM_LBUTTONDOWN: {
        RECT client{}; GetClientRect(window_,&client);
        if(controller_.model().hit_exit_affordance(GET_X_LPARAM(lp),GET_Y_LPARAM(lp),client.right,client.bottom,GetDpiForWindow(window_))) {
            fullscreen(true); return 0;
        }
        if(r.server && r.inputHost && r.presentation && r.video && r.server->legacy_input_allowed()) {
            const auto s=r.presentation->snapshot();
            if(r.video->input_geometry_current(s.generation,s.videoWidth,s.videoHeight)
                && view_.hit_begin_input(window_,GET_X_LPARAM(lp),GET_Y_LPARAM(lp),s)) r.inputHost->begin(s.generation);
        } return 0;
    }
    case WM_MOUSEMOVE: {
        RECT client{}; GetClientRect(window_,&client);
        const bool old=controller_.model().exit_affordance_visible();
        controller_.model().update_exit_affordance(GET_X_LPARAM(lp),GET_Y_LPARAM(lp),client.right,client.bottom,GetDpiForWindow(window_));
        if(old!=controller_.model().exit_affordance_visible()) InvalidateRect(window_,nullptr,FALSE);
        return 0;
    }
    case WM_INPUT: if(r.inputHost) r.inputHost->handle_raw_input(lp); return 0;
    case WM_KILLFOCUS: if(r.inputHost) r.inputHost->focus_lost(); return 0;
    case WM_ACTIVATE: refresh(); return 0;
    case WM_SIZE: if(r.video && wp!=SIZE_MINIMIZED) r.video->resize(); return 0;
    case WM_GETMINMAXINFO: controller_.apply_minimum(window_,reinterpret_cast<MINMAXINFO*>(lp)); return 0;
    case WM_DPICHANGED: {
        auto* bounds=reinterpret_cast<RECT*>(lp);
        if(windowed) SetWindowPos(window_,nullptr,bounds->left,bounds->top,bounds->right-bounds->left,
            bounds->bottom-bounds->top,SWP_NOACTIVATE|SWP_NOZORDER);
        return 0;
    }
    case WindowsInputOwnershipHost::releaseMessage:
        if(r.inputHost) r.inputHost->complete_driver_release(wp,lp); return 0;
    case WM_APP+3: if(r.inputHost) r.inputHost->connection_lost(wp); refresh(); return 0;
    case WindowsSessionInspectorMailbox::wakeMessage:
        if(r.inspectorMailbox.drain(window_)) refresh(); return 0;
    case WM_TIMER: if(wp==WindowsSessionInspectorMailbox::timerId && r.inspectorMailbox.drain(window_)) refresh(); return 0;
    case WM_ERASEBKGND: return 1;
    case WM_PAINT: {
        PAINTSTRUCT paint{}; auto dc=BeginPaint(window_,&paint); RECT bounds{}; GetClientRect(window_,&bounds);
        if(r.presentation && r.presentation->snapshot().shows_video()) view_.paint(window_,dc,bounds,r.presentation->snapshot(),r.inspectorMailbox.current(),
            windows_product_composition(),
            !windowed,controller_.model().exit_affordance_visible());
        else {
            auto brush=CreateSolidBrush(RGB(247,244,239)); FillRect(dc,&bounds,brush); DeleteObject(brush);
            auto font=CreateFontW(-MulDiv(16,GetDpiForWindow(window_),96),0,0,0,FW_NORMAL,FALSE,FALSE,FALSE,
                DEFAULT_CHARSET,OUT_DEFAULT_PRECIS,CLIP_DEFAULT_PRECIS,CLEARTYPE_QUALITY,DEFAULT_PITCH,L"Segoe UI");
            auto old=SelectObject(dc,font); SetTextColor(dc,RGB(40,35,31)); SetBkMode(dc,TRANSPARENT);
            InflateRect(&bounds,-24,-48); DrawTextW(dc,L"等待画面\n\n请在另一台设备上选择投出本机。\n\n尚未呈现画面 · 仅查看\n控制可用性请查看“控制说明”。",-1,&bounds,DT_WORDBREAK);
            SelectObject(dc,old); DeleteObject(font);
        }
        EndPaint(window_,&paint); return 0;
    }
    case WM_CLOSE: stop_and_hide(); return 0;
    }
    return DefWindowProcW(window_,msg,wp,lp);
}
} // namespace superconnect
#endif
