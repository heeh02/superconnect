#include "win/windows_device_home.hpp"
#include "win/windows_mirror_window.hpp"
#include "win/windows_source_view.hpp"
#include "win/windows_receiver_identity.hpp"
#include <atomic>
#include <chrono>
#include <future>
#include <thread>
#include <iostream>
#include <cstdlib>

using namespace superconnect;
void require(bool value,const char* reason) { if(!value) { std::cerr<<"FAIL: "<<reason<<'\n'; std::exit(1); } }
int main() {
    HWND main=CreateWindowExW(WS_EX_CONTROLPARENT,L"STATIC",L"Device home fixture",WS_OVERLAPPEDWINDOW,
        0,0,960,680,nullptr,nullptr,GetModuleHandleW(nullptr),nullptr);
    require(main!=nullptr,"main HWND created");
    WindowsDeviceHome home; require(home.create(main),"production home controls create");
    WindowsSourceView source; int shares=0;
    require(source.create_controls(home.send_panel(),[&](auto){++shares;},[]{ }),"Source form belongs to home task panel");
    ReceiverPresentationSnapshot receiving{};
    require(windows_receiver_addresses(8890, true) == L"127.0.0.1:8890"
            && windows_receiver_addresses(0, true).empty(),
            "development address respects loopback isolation and rejects port zero");
    require(home.command(WindowsDeviceHome::quickReceiveCommand)
            && home.page() == WindowsHomePage::receive, "Receive shortcut opens the receiver details");
    const auto addresses = GetDlgItem(main, WindowsDeviceHome::addressControl);
    require(addresses && (GetWindowLongPtrW(addresses, GWL_STYLE) & ES_READONLY)
            && GetWindowTextLengthW(addresses) > 0, "address and readiness text is read-only and selectable");
    require(home.command(WindowsDeviceHome::quickSendCommand)
            && home.page() == WindowsHomePage::send && GetWindowTextLengthW(addresses) == 0,
            "leaving Receive clears local details and opens the requested task");
    receiving.listenerReady = true;
    home.refresh(receiving, WindowsSourceRuntimeState::idle);
    home.command(WindowsDeviceHome::sendCommand);
    require(std::wstring_view(home.summary_text()).find(L"选择接收设备地址") != std::wstring_view::npos,
        "send summary uses Source task, not ready Receiver listener");
    home.refresh(receiving, WindowsSourceRuntimeState::streaming);
    require(std::wstring_view(home.summary_text()) == L"正在投屏 · 仅查看",
        "send summary projects actual Source streaming fact");
    const auto stopCurrent = GetDlgItem(main, WindowsDeviceHome::stopCurrentCommand);
    require(stopCurrent != nullptr, "global Stop is a real native button");
    const auto settings = GetDlgItem(main, WindowsDeviceHome::settingsCommand);
    const auto forget = GetDlgItem(main, WindowsDeviceHome::forgetAllCommand);
    require(settings && forget && (GetWindowLongPtrW(forget, GWL_STYLE) & WS_TABSTOP),
            "privacy settings and forget control are native keyboard-accessible buttons");
    require(home.command(WindowsDeviceHome::settingsCommand)
            && home.page() == WindowsHomePage::settings
            && (GetWindowLongPtrW(forget, GWL_STYLE) & WS_VISIBLE),
            "settings exposes the explicit local pairing reset action");
    require(!home.command(WindowsDeviceHome::forgetAllCommand),
            "page navigation alone cannot reset trust or bypass the application confirmation");
    for (const auto page : {WindowsDeviceHome::devicesCommand, WindowsDeviceHome::sendCommand,
             WindowsDeviceHome::receiveCommand, WindowsDeviceHome::helpCommand,
             WindowsDeviceHome::settingsCommand}) {
        home.command(page);
        require((GetWindowLongPtrW(stopCurrent, GWL_STYLE) & WS_VISIBLE)
                && IsWindowEnabled(stopCurrent), "global Stop remains reachable on every page while sending");
    }
    home.refresh(receiving, WindowsSourceRuntimeState::stopping);
    require(!IsWindowEnabled(stopCurrent), "stop already requested is shown without repeated actions");
    home.refresh(receiving, WindowsSourceRuntimeState::recovering);
    require(IsWindowEnabled(stopCurrent), "source recovery can always be stopped");
    RustReceiverPresentation retry(false);
    require(retry.available(), "Rust listener projection is available");
    for (const bool anotherRoute : {false, true}) {
        require(retry.apply({ReceiverPresentationFact::listenerRetryScheduled, 0, 500, 0, anotherRoute}).accepted,
            "real listener retry event is accepted");
        const auto snapshot = retry.snapshot();
        home.refresh(snapshot, WindowsSourceRuntimeState::idle);
        require(snapshot.generation == 0 && snapshot.phase == ReceiverPhase::recovering
                && snapshot.listenerReady == anotherRoute && !windows_receiver_session_in_progress(snapshot)
                && !IsWindowEnabled(stopCurrent),
            "listener recovery without a peer cannot expose Stop or trigger role confirmation");
        require(std::wstring_view(home.summary_text()).find(anotherRoute ? L"其他地址" : L"接收服务")
                != std::wstring_view::npos, "listener retry describes available routes and never a lost stream");
    }
    receiving.generation = 42;
    for (const auto phase : {ReceiverPhase::authenticating, ReceiverPhase::awaitingApproval,
             ReceiverPhase::preparingMedia, ReceiverPhase::awaitingAnchor, ReceiverPhase::streaming,
             ReceiverPhase::recovering, ReceiverPhase::degraded}) {
        receiving.phase = phase;
        home.refresh(receiving, WindowsSourceRuntimeState::idle);
        require(IsWindowEnabled(stopCurrent), "pending, connected and recovering receiver can be stopped");
    }
    receiving.phase = ReceiverPhase::awaitingApproval;
    home.refresh(receiving, WindowsSourceRuntimeState::idle);
    home.command(WindowsDeviceHome::sendCommand);
    require(std::wstring_view(home.summary_text()).find(L"连接请求") != std::wstring_view::npos,
        "opening Send does not hide a pending receiver connection");
    receiving.generation = 0;
    receiving.phase = ReceiverPhase::listening;
    home.refresh(receiving, WindowsSourceRuntimeState::idle);
    require(!IsWindowEnabled(stopCurrent), "an idle listener is not presented as an active shared session");
    home.refresh(receiving, WindowsSourceRuntimeState::idle, true);
    require(IsWindowEnabled(stopCurrent)
            && std::wstring_view(home.summary_text()).find(L"准备投出") != std::wstring_view::npos,
        "pending role handoff or queued source start exposes Stop before the runtime leaves idle");
    home.refresh(receiving, WindowsSourceRuntimeState::idle, false);
    require(!IsWindowEnabled(stopCurrent), "retired pending source leaves the listener available");
    source.update_controls({}, false);
    require(IsWindowEnabled(GetDlgItem(home.send_panel(), WindowsSourceView::shareControl)),
        "Share is enabled on the first launch");
    const auto edit = GetDlgItem(home.send_panel(), WindowsSourceView::endpointControl);
    const auto lookup = GetDlgItem(home.send_panel(), WindowsSourceView::discoveryControl);
    require(lookup && IsWindowEnabled(lookup) && (GetWindowLongPtrW(lookup, GWL_STYLE) & WS_TABSTOP),
        "Standard has an explicit keyboard-accessible device lookup");
    source.update_controls({}, true);
    require(!IsWindowEnabled(lookup) && !IsWindowEnabled(edit),
        "a pending handoff locks both forms of address selection");
    source.update_controls({}, false);
    std::cout << "address style=" << std::hex << GetWindowLongPtrW(edit, GWL_STYLE)
        << " exstyle=" << GetWindowLongPtrW(edit, GWL_EXSTYLE) << std::dec << std::endl;
    require((GetWindowLongPtrW(edit, GWL_EXSTYLE) & WS_EX_CLIENTEDGE) != 0,
        "address EDIT has a native field outline");
    const auto combo = GetDlgItem(home.send_panel(), WindowsSourceView::monitorControl);
    const auto monitors = WindowsSourceView::enumerate_monitors();
    require(!monitors.empty(), "native fixture has a real monitor");
    wchar_t monitorLabel[256]{};
    SendMessageW(combo, CB_GETLBTEXT, 0, reinterpret_cast<LPARAM>(monitorLabel));
    const auto expectedLabel = L"显示器1 · " + std::to_wstring(monitors[0].width)
        + L"×" + std::to_wstring(monitors[0].height);
    require(monitorLabel == expectedLabel, "native combo hides raw DISPLAY identifier, preserves dimensions");
    SetWindowTextW(edit, L"127.0.0.1");
    const auto intent = source.selected_intent();
    require(intent && intent->endpoint.port == 8888, "friendly address copy preserves fixed protocol port");
    require(intent->monitor.monitor == monitors[0].monitor && intent->monitor.width == monitors[0].width
        && intent->monitor.height == monitors[0].height && intent->monitor.rotation == monitors[0].rotation,
        "friendly monitor label preserves the actual native capture selection");
    auto replacement = monitors.front();
    replacement.deviceName += L"-different";
    require(!WindowsSourceView::monitor_available(replacement), "reject a reused monitor handle");
    require(source.update_monitors({replacement, monitors.front()})
            && source.selected_intent()->monitor == monitors.front(),
            "monitor reordering preserves the exact selection");
    require(!source.update_monitors({replacement}) && !source.selected_intent(),
            "a replacement display is never implicitly selected");
    source.update_controls({}, false);
    require(!IsWindowEnabled(GetDlgItem(home.send_panel(), WindowsSourceView::shareControl))
            && IsWindowEnabled(combo), "changed displays require an explicit choice before Share");
    auto unsupported = monitors.front();
    unsupported.width |= 1;
    require(!source.update_monitors({unsupported}), "an unsupported replacement needs explicit selection");
    SendMessageW(combo, CB_SETCURSEL, 0, 0);
    require(source.handle_command(MAKEWPARAM(WindowsSourceView::monitorControl, CBN_SELCHANGE))
            && !source.selected_intent(), "unsupported geometry cannot produce a Share request");
    source.update_controls({}, false);
    wchar_t warning[256]{};
    GetWindowTextW(GetDlgItem(home.send_panel(), WindowsSourceView::statusControl), warning, 256);
    require(!IsWindowEnabled(GetDlgItem(home.send_panel(), WindowsSourceView::shareControl))
            && std::wstring_view(warning).find(L"分辨率") != std::wstring_view::npos,
            "show resolution guidance without stopping the receiver");
    require(!source.refresh_monitors() && !source.selected_intent(),
            "returning monitors still require explicit selection");
    SendMessageW(combo, CB_SETCURSEL, 0, 0);
    require(source.handle_command(MAKEWPARAM(WindowsSourceView::monitorControl, CBN_SELCHANGE))
            && source.selected_intent().has_value(), "manual selection restores sharing");
    source.update_controls({}, false);
    require(IsWindowEnabled(GetDlgItem(home.send_panel(), WindowsSourceView::shareControl)),
            "Share becomes available after display selection");
    SetWindowTextW(edit, L"");
    std::atomic<HWND> consentOwner{main};
    std::unique_ptr<WindowsInputOwnershipHost> input;
    std::unique_ptr<WindowsReceiverServer> server;
    std::unique_ptr<WindowsVideoPipeline> video;
    auto presentation=std::make_unique<RustReceiverPresentation>(true);
    WindowsSessionInspectorMailbox inspector;
    WindowsMirrorWindow mirror; int stops=0;
    require(mirror.create([&] { return WindowsReceiverRuntimeContext{input,server,video,presentation,
        mirror.window_owner(),consentOwner,inspector,{}}; },[&]{++stops;}),"production mirror HWND created");
    require(mirror.hwnd()!=main && GetAncestor(mirror.hwnd(),GA_ROOT)==mirror.hwnd(),"mirror is a separate top-level window");
    require(GetParent(home.send_panel())==main && !GetDlgItem(mirror.hwnd(),WindowsSourceView::endpointControl),
        "Source/address controls never belong to the mirror");
    using namespace std::chrono_literals;
    using Clock = std::chrono::steady_clock;
    WindowsPairingPrompt prompt;
    const WindowsReceiverRuntimeContext consentContext{
        input,server,video,presentation,mirror.window_owner(),consentOwner,inspector,{},&prompt};
    auto gate = std::make_shared<WindowsPairingWindow>();
    const auto approval = make_windows_receiver_approval_callback(consentContext,gate);
    std::atomic<bool> valid{true};
    const auto arm = [&] {
        *gate = WindowsPairingWindow{Clock::now() + 2s,[&] { return valid.load(); }};
    };
    const auto ask = [&] {
        arm();
        return std::async(std::launch::async,[&] {
            return approval("fixture-peer","Linux development receiver");
        });
    };
    const auto pending = [&] {
        const auto deadline = Clock::now() + 1s;
        while (Clock::now() < deadline) {
            if (auto ticket = prompt.pending(main)) return ticket;
            std::this_thread::sleep_for(1ms);
        }
        std::cerr << "No pending consent request" << std::endl;
        std::exit(1);
    };
    require(!IsWindowVisible(main), "valid hub consent owner is allowed before startup shows it");
    auto first = ask();
    const auto stale = pending();
    require(!prompt.pending(mirror.hwnd()) && stale->owner == main
            && stale->text.find(L"Linux development receiver") != std::wstring::npos,
            "same-process hub exclusively owns the named request");
    prompt.answer(stale,false);
    prompt.answer(stale,true);
    require(!first.get(),"No cannot be reversed");
    auto second = ask();
    auto ticket = pending();
    prompt.answer(stale,true);
    require(prompt.pending(main) == ticket,"a stale answer cannot settle a new request");
    prompt.answer(ticket,true);
    require(second.get(),"explicit Yes on the current request approves");
    require(!approval("fixture-peer","Linux development receiver"),"consent gate consumed once");
    auto stopped = ask();
    ticket = pending();
    valid.store(false);
    prompt.answer(ticket,true);
    require(!stopped.get(),"stop wins against late Yes");
    valid.store(true);
    auto closing = ask();
    ticket = pending();
    consentOwner.store(nullptr);
    prompt.answer(ticket,true);
    require(!closing.get(),"missing hub at decision time denies approval");
    arm();
    require(!approval("fixture-peer","Linux development receiver") && !prompt.pending(main),
            "missing consent owner denies enrollment without an unowned desktop prompt");
    consentOwner.store(main);
    *gate = {Clock::now() + 60ms,[] { return true; }};
    require(!approval("fixture-peer","Linux development receiver") && !prompt.pending(main),
            "unanswered prompt times out without a responsive UI");
    *gate = {Clock::now(),[] { return true; }};
    require(!approval("fixture-peer","Linux development receiver") && !prompt.pending(main),
            "an expired window cannot be reused");
    auto dismissed = ask();
    ticket = pending();
    prompt.dismiss();
    require(!dismissed.get(),"dismiss cancels a pending request even without UI dispatch");
    for(const auto width:{960,720}) {
        SetWindowPos(main,nullptr,0,0,width,680,SWP_NOMOVE|SWP_NOZORDER);
        home.layout(); source.layout_controls();
        RECT panel{},field{}; GetClientRect(home.send_panel(),&panel);
        GetWindowRect(GetDlgItem(home.send_panel(),WindowsSourceView::endpointControl),&field);
        MapWindowPoints(nullptr,home.send_panel(),reinterpret_cast<POINT*>(&field),2);
        require(field.left>=0 && field.right<=panel.right,"home Source field fits at supported widths");
        RECT lookupBounds{};
        GetWindowRect(lookup, &lookupBounds);
        MapWindowPoints(nullptr, home.send_panel(), reinterpret_cast<POINT*>(&lookupBounds), 2);
        require(field.right <= lookupBounds.left && lookupBounds.right <= panel.right
                && lookupBounds.right > lookupBounds.left,
            "lookup is next to the address field and in bounds");
        RECT client{},stopBounds{};
        GetClientRect(main,&client); GetWindowRect(stopCurrent,&stopBounds);
        MapWindowPoints(nullptr,main,reinterpret_cast<POINT*>(&stopBounds),2);
        require(stopBounds.left>=0 && stopBounds.right<=client.right
                && stopBounds.top>=0 && stopBounds.bottom<=client.bottom,
            "global Stop fits within the native window at supported sizes");
    }
    for (const int height : {400, 420, 440, 520}) {
        const auto dpi = GetDpiForWindow(main);
        RECT requested{0, 0, MulDiv(720, dpi, 96), MulDiv(height, dpi, 96)};
        AdjustWindowRectExForDpi(&requested, WS_OVERLAPPEDWINDOW, FALSE, WS_EX_CONTROLPARENT, dpi);
        SetWindowPos(main, nullptr, 0, 0, requested.right - requested.left,
            requested.bottom - requested.top, SWP_NOMOVE | SWP_NOZORDER);
        home.command(WindowsDeviceHome::settingsCommand);
        RECT client{}, settingsBounds{}, stopBounds{};
        GetClientRect(main, &client);
        for (const auto control : {settings, stopCurrent, forget}) {
            RECT bounds{};
            GetWindowRect(control, &bounds);
            MapWindowPoints(nullptr, main, reinterpret_cast<POINT*>(&bounds), 2);
            require(bounds.left >= 0 && bounds.right <= client.right && bounds.top >= 0
                    && bounds.bottom <= client.bottom,
                    "settings, reset and global Stop fit a short high-DPI work area");
        }
        GetWindowRect(settings, &settingsBounds);
        GetWindowRect(stopCurrent, &stopBounds);
        require(settingsBounds.bottom <= stopBounds.top, "compact settings navigation does not overlap Stop");
    }
    home.command(WindowsDeviceHome::sendCommand);
    source.layout_controls();
    require(source.handle_command(MAKEWPARAM(WindowsSourceView::shareControl,BN_CLICKED)),
        "the Share button handles validation locally");
    wchar_t error[256]{};
    GetWindowTextW(GetDlgItem(home.send_panel(),WindowsSourceView::statusControl),error,256);
    require(shares==0 && std::wstring_view(error).find(L"请输入")!=std::wstring_view::npos,
        "empty address has visible error and cannot emit Share");
    SetWindowTextW(GetDlgItem(home.send_panel(),WindowsSourceView::endpointControl),L"invalid address");
    require(source.handle_command(MAKEWPARAM(WindowsSourceView::shareControl,BN_CLICKED)),
        "the Share button handles validation locally");
    require(shares==0,"invalid address cannot emit Share");
    GetWindowTextW(GetDlgItem(home.send_panel(),WindowsSourceView::statusControl),error,256);
    require(std::wstring_view(error).find(L"8888") == std::wstring_view::npos,
        "validation guides receiver address without engineering port terminology");
    DWORD selectionStart = 0, selectionEnd = 0;
    SendMessageW(edit, EM_GETSEL, reinterpret_cast<WPARAM>(&selectionStart), reinterpret_cast<LPARAM>(&selectionEnd));
    require(selectionStart == 0 && selectionEnd == 15, "invalid address selects full native EDIT contents for correction");
    home.command(WindowsDeviceHome::devicesCommand);
    const auto quickSend = GetDlgItem(main, WindowsDeviceHome::quickSendCommand);
    const auto quickReceive = GetDlgItem(main, WindowsDeviceHome::quickReceiveCommand);
    const auto mirrorButton = GetDlgItem(main, WindowsDeviceHome::mirrorCommand);
    require(GetNextDlgTabItem(main, quickSend, FALSE) == quickReceive
            && GetNextDlgTabItem(main, quickReceive, TRUE) == quickSend
            && GetNextDlgTabItem(main, quickReceive, FALSE) == mirrorButton,
            "native forward and reverse tab order follows visible task cards");
    require(!(GetWindowLongPtrW(forget, GWL_STYLE) & WS_VISIBLE)
            && GetNextDlgTabItem(main, GetDlgItem(main, WindowsDeviceHome::helpCommand), FALSE) == settings,
            "settings follows Help in the navigation and reset stays off other pages");
    require(home.command(WindowsDeviceHome::sendCommand)
            && GetNextDlgTabItem(main, edit, FALSE) == lookup
            && GetNextDlgTabItem(main, lookup, FALSE) == combo
            && GetNextDlgTabItem(main, combo, TRUE) == lookup
            && GetNextDlgTabItem(main, lookup, TRUE) == edit,
            "keyboard navigation enters the nested send form");
    mirror.show(); SendMessageW(mirror.hwnd(),WM_CLOSE,0,0);
    require(stops==1 && IsWindow(main) && !IsWindowVisible(mirror.hwnd()),"mirror close stops peer once and preserves home");
    source.destroy_controls(); mirror.destroy(); home.destroy(); DestroyWindow(main);
    std::cout<<"PASS: separate native home/mirror, unclipped Source and address feedback, mirror close\n";
}
