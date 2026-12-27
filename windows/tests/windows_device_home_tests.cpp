#include "win/windows_device_home.hpp"
#include "win/windows_mirror_window.hpp"
#include "win/windows_source_view.hpp"
#include "win/windows_source_frame_copy.hpp"
#include "win/windows_source_capture_device.hpp"
#include "win/windows_receiver_identity.hpp"
#include <atomic>
#include <cstring>
#include <vector>
#include <chrono>
#include <future>
#include <thread>
#include <iostream>
#include <cstdlib>

using namespace superconnect;
void require(bool value,const char* reason) { if(!value) { std::cerr<<"FAIL: "<<reason<<'\n'; std::exit(1); } }
void check_picker_lifetime() {
    WindowsPickTicket closed;
    require(closed.close() && !closed.finish(WindowsPickState::selected)
            && closed.state() == WindowsPickState::closed, "close before publication wins");
    WindowsPickTicket retired;
    require(retired.retire() == WindowsPickState::pending
            && !retired.finish(WindowsPickState::selected) && !retired.close(),
            "a late picker completion cannot revive a retired operation");
    WindowsPickTicket cancelled;
    require(cancelled.finish(WindowsPickState::cancelled)
            && !cancelled.finish(WindowsPickState::selected), "cancel is final for this picker");
    WindowsPickTicket accepted;
    require(accepted.finish(WindowsPickState::selected) && accepted.close()
            && !accepted.finish(WindowsPickState::selected), "closed target cannot be selected again");
    WindowsSourceCapture capture;
    require(!capture.start_picked({}, 1, [](WindowsSourceFrame) {}) && !capture.running(),
            "a missing system item never selects the default monitor");
}

void check_odd_window_copy() {
    using Microsoft::WRL::ComPtr;
    constexpr WindowsPickedSize raw{641, 361};
    static_assert(raw.encoded_width() == 640 && raw.encoded_height() == 360);
    static_assert(raw != WindowsPickedSize{640, 360});
    static_assert(!WindowsPickedSize{1, 2}.valid() && !WindowsPickedSize{640, 0}.valid());
    static_assert(!WindowsPickedSize{16385, 2}.valid());
    ComPtr<ID3D11Device> device;
    ComPtr<ID3D11DeviceContext> context;
    const bool hardware = create_windows_source_capture_device(device, context);
    if (!hardware) {
        require(SUCCEEDED(D3D11CreateDevice(nullptr, D3D_DRIVER_TYPE_WARP, nullptr,
            D3D11_CREATE_DEVICE_BGRA_SUPPORT, nullptr, 0, D3D11_SDK_VERSION,
            &device, nullptr, &context)), "a D3D11 fixture device is available");
    }
    D3D11_TEXTURE2D_DESC desc{};
    desc.Width = raw.width;
    desc.Height = raw.height;
    desc.Format = DXGI_FORMAT_B8G8R8A8_UNORM;
    desc.ArraySize = desc.MipLevels = desc.SampleDesc.Count = 1;
    desc.Usage = D3D11_USAGE_DEFAULT;
    std::vector<std::uint32_t> pixels(raw.width * raw.height, 0xffee7711U);
    for (unsigned y = 0; y < raw.encoded_height(); ++y) {
        for (unsigned x = 0; x < raw.encoded_width(); ++x) {
            pixels[y * raw.width + x] = 0xff000000U | (y << 12) | x;
        }
    }
    D3D11_SUBRESOURCE_DATA data{pixels.data(), raw.width * 4U, 0};
    ComPtr<ID3D11Texture2D> source, output, staging;
    require(SUCCEEDED(device->CreateTexture2D(&desc, &data, &source)), "odd test texture");
    WindowsSourceFrameCopy copy;
    require(copy.copy(device.Get(), context.Get(), source.Get(), raw.encoded_width(),
                      raw.encoded_height(), output), "copy an odd-size view-only target");
    output->GetDesc(&desc);
    require(desc.Width == 640 && desc.Height == 360, "NV12 canvas uses the even interior");
    desc.Usage = D3D11_USAGE_STAGING;
    desc.CPUAccessFlags = D3D11_CPU_ACCESS_READ;
    require(SUCCEEDED(device->CreateTexture2D(&desc, nullptr, &staging)), "readback texture");
    context->CopyResource(staging.Get(), output.Get());
    D3D11_MAPPED_SUBRESOURCE mapped{};
    require(SUCCEEDED(context->Map(staging.Get(), 0, D3D11_MAP_READ, 0, &mapped)), "map readback");
    for (unsigned y = 0; y < desc.Height; ++y) {
        const auto* row = static_cast<const std::uint8_t*>(mapped.pData)
            + static_cast<std::size_t>(y) * mapped.RowPitch;
        require(std::memcmp(row, pixels.data() + y * raw.width, desc.Width * 4) == 0,
                "all origin-aligned pixels survive and odd right/bottom padding is omitted");
    }
    context->Unmap(staging.Get(), 0);
    std::cout << "PICKER_COPY hardware=" << hardware << " input=641x361 output=640x360" << std::endl;
}

namespace superconnect { int windows_source_picker_lab(std::string_view mode); }
int main(int argc, char** argv) {
    if (argc != 1) return argc == 2 ? windows_source_picker_lab(argv[1]) : 1;
    check_picker_lifetime();
    check_odd_window_copy();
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
    // This fixture has a deliberately hidden owner. No system picker or
    // capture is opened in unattended CTest. A failed choice must retire
    // the previous monitor and require an explicit new selection.
    const auto pick = GetDlgItem(home.send_panel(), WindowsSourceView::pickerControl);
    require(pick && IsWindowEnabled(pick) && !IsWindowVisible(main), "system picker action exists");
    require(source.handle_command(MAKEWPARAM(WindowsSourceView::pickerControl, BN_CLICKED)),
            "failed picker invocation handled");
    source.update_controls({}, false);
    require(!source.selected_intent() && SendMessageW(combo, CB_GETCURSEL, 0, 0) == CB_ERR
            && !IsWindowEnabled(GetDlgItem(home.send_panel(), WindowsSourceView::shareControl)),
            "no implicit screen after a failed picker");
    require(source.handle_command(MAKEWPARAM(WindowsSourceView::pickerWake, BN_CLICKED))
            && source.handle_command(MAKEWPARAM(WindowsSourceView::shareControl, BN_CLICKED))
            && !shares, "late wake and disabled Share cannot send a previous selection");
    SendMessageW(combo, CB_SETCURSEL, 0, 0);
    require(source.handle_command(MAKEWPARAM(WindowsSourceView::monitorControl, CBN_SELCHANGE))
            && source.selected_intent().has_value(), "explicit monitor choice restores the target");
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
    home.command(WindowsDeviceHome::devicesCommand);
    const auto quickSend = GetDlgItem(main, WindowsDeviceHome::quickSendCommand);
    const auto quickReceive = GetDlgItem(main, WindowsDeviceHome::quickReceiveCommand);
    const auto mirrorButton = GetDlgItem(main, WindowsDeviceHome::mirrorCommand);
    require(GetNextDlgTabItem(main, quickSend, FALSE) == quickReceive
            && GetNextDlgTabItem(main, quickReceive, TRUE) == quickSend
            && GetNextDlgTabItem(main, quickReceive, FALSE) == mirrorButton,
            "native forward and reverse tab order follows visible task cards");
    require(home.command(WindowsDeviceHome::sendCommand)
            && GetNextDlgTabItem(main, edit, FALSE) == combo
            && GetNextDlgTabItem(main, combo, TRUE) == edit,
            "keyboard navigation enters the nested send form");
    mirror.show(); SendMessageW(mirror.hwnd(),WM_CLOSE,0,0);
    require(stops==1 && IsWindow(main) && !IsWindowVisible(mirror.hwnd()),"mirror close stops peer once and preserves home");
    source.destroy_controls(); mirror.destroy(); home.destroy(); DestroyWindow(main);
    std::cout<<"PASS: separate native home/mirror, unclipped Source and address feedback, mirror close\n";
}
