#include "win/windows_device_home.hpp"
#include "win/windows_mirror_window.hpp"
#include "win/windows_source_view.hpp"
#include <atomic>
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
    receiving.listenerReady = true;
    home.refresh(receiving, WindowsSourceRuntimeState::idle);
    home.command(WindowsDeviceHome::sendCommand);
    require(std::wstring_view(home.summary_text()).find(L"选择接收设备地址") != std::wstring_view::npos,
        "send summary uses Source task, not ready Receiver listener");
    home.refresh(receiving, WindowsSourceRuntimeState::streaming);
    require(std::wstring_view(home.summary_text()) == L"正在投屏 · 仅查看",
        "send summary projects actual Source streaming fact");
    home.refresh(receiving, WindowsSourceRuntimeState::idle);
    source.update_controls({}, false);
    require(IsWindowEnabled(GetDlgItem(home.send_panel(), WindowsSourceView::shareControl)),
        "Share is enabled on the first launch");
    const auto edit = GetDlgItem(home.send_panel(), WindowsSourceView::endpointControl);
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
    const WindowsReceiverRuntimeContext consentContext{
        input,server,video,presentation,mirror.window_owner(),consentOwner,inspector,{}};
    require(!IsWindowVisible(main), "valid hub consent owner is allowed before startup shows it");
    HWND promptedOwner=nullptr; int promptCalls=0;
    const auto approval=make_windows_receiver_approval_callback(consentContext,
        [&](HWND owner,const wchar_t*,const wchar_t*,unsigned int flags) {
            ++promptCalls; promptedOwner=owner;
            require((flags&MB_YESNO)==MB_YESNO, "consent prompt remains a Yes/No decision");
            return IDNO;
        });
    require(!approval("fixture-peer","Linux development receiver"),
        "recorded No decision denies enrollment");
    DWORD promptedProcess=0;
    require(promptCalls==1 && promptedOwner==main && promptedOwner!=mirror.hwnd()
        && GetWindowThreadProcessId(promptedOwner,&promptedProcess)!=0
        && promptedProcess==GetCurrentProcessId(),
        "actual receiver approval callback is routed to the same-process hub HWND");
    consentOwner.store(nullptr);
    require(!approval("fixture-peer","Linux development receiver") && promptCalls==1,
        "missing consent owner denies enrollment without an unowned desktop prompt");
    for(const auto width:{960,720}) {
        SetWindowPos(main,nullptr,0,0,width,680,SWP_NOMOVE|SWP_NOZORDER);
        home.layout(); source.layout_controls();
        RECT panel{},field{}; GetClientRect(home.send_panel(),&panel);
        GetWindowRect(GetDlgItem(home.send_panel(),WindowsSourceView::endpointControl),&field);
        MapWindowPoints(nullptr,home.send_panel(),reinterpret_cast<POINT*>(&field),2);
        require(field.left>=0 && field.right<=panel.right,"home Source field fits at supported widths");
    }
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
    mirror.show(); SendMessageW(mirror.hwnd(),WM_CLOSE,0,0);
    require(stops==1 && IsWindow(main) && !IsWindowVisible(mirror.hwnd()),"mirror close stops peer once and preserves home");
    source.destroy_controls(); mirror.destroy(); home.destroy(); DestroyWindow(main);
    std::cout<<"PASS: separate native home/mirror, unclipped Source and address feedback, mirror close\n";
}
