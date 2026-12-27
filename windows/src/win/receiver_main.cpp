#ifdef _WIN32

#include "win/windows_receiver_server.hpp"
#include "win/cng_receiver_authenticator.hpp"
#include "core/rust_receiver_presentation.hpp"
#include "presentation/receiver_layout.hpp"
#include "presentation/receiver_presentation.hpp"
#include "product/windows_product_composition.hpp"
#include "win/windows_input_ownership_host.hpp"
#include "win/windows_receiver_identity.hpp"
#include "win/windows_receiver_view.hpp"
#include "win/windows_session_inspector_mailbox.hpp"
#include "win/windows_video_pipeline.hpp"
#include "win/windows_input_presentation.hpp"
#include "win/windows_receiver_runtime.hpp"
#include "win/windows_receiver_window.hpp"
#include "win/windows_source_controller.hpp"
#include "win/windows_source_product_runtime.hpp"
#include "win/windows_window_controller.hpp"
#include "win/windows_device_home.hpp"
#include "win/windows_mirror_window.hpp"
#include "win/windows_peer_secret_store.hpp"
#include <wtsapi32.h>
#include <windows.h>
#include <windowsx.h>
#include <algorithm>
#include <atomic>
#include <cstdint>
#include <deque>
#include <memory>
#include <mutex>
#include <string>
#include <string_view>
#include <thread>
#include <utility>
namespace {

constexpr UINT kPresentationMessage = WM_APP + 2;
constexpr UINT kReceiverStoppedMessage = WM_APP + 6;
constexpr UINT kSourceChangedMessage = WM_APP + 7;
std::unique_ptr<superconnect::WindowsInputOwnershipHost> gInputHost;
std::unique_ptr<superconnect::WindowsReceiverServer> gServer;
std::unique_ptr<superconnect::WindowsVideoPipeline> gVideo;
std::unique_ptr<superconnect::RustReceiverPresentation> gPresentation;
std::unique_ptr<superconnect::WindowsSourceRuntime> gSourceRuntime;
std::unique_ptr<superconnect::WindowsSourceController> gSourceController;
superconnect::WindowsDeviceHome gHome;
superconnect::WindowsMirrorWindow gMirror;

superconnect::WindowsSessionInspectorMailbox gInspectorMailbox;
superconnect::WindowsPairingPrompt gPairingPrompt;
std::atomic<HWND> gWindow{nullptr};
std::atomic<bool> gReceiverStopCompleted{false};
bool gClosePromptOpen = false;
bool gRolePromptOpen = false;
bool gForgetTrustedOnExit = false;
std::uint64_t gSourceIntentRevision = 0;
std::jthread gReceiverStopWorker;
std::mutex gPresentationMutex;
std::deque<superconnect::ReceiverPresentationEvent> gPresentationMailbox;

void post_source_changed() {
    if (const HWND window = gWindow.load(); window != nullptr) {
        PostMessageW(window, kSourceChangedMessage, 0, 0);
    }
}

void post_presentation(superconnect::ReceiverPresentationEvent event) {
    std::scoped_lock lock(gPresentationMutex);
    const HWND window = gWindow.load();
    if (window == nullptr) return;
    const bool replaceProgress = event.fact
            == superconnect::ReceiverPresentationFact::mediaProgress
        && !gPresentationMailbox.empty()
        && gPresentationMailbox.back().fact
            == superconnect::ReceiverPresentationFact::mediaProgress
        && gPresentationMailbox.back().generation == event.generation;
    if (replaceProgress) gPresentationMailbox.back() = event;
    else gPresentationMailbox.push_back(event);
    // A queued notification drains the entire mailbox. Extra wakeups for
    // replaced progress events would repaint stale snapshots on a busy UI.
    if (!replaceProgress && gPresentationMailbox.size() == 1
        && !PostMessageW(window, kPresentationMessage, 0, 0)) {
        gPresentationMailbox.pop_back();
    }
}

void clear_presentation_mailbox() {
    std::scoped_lock lock(gPresentationMutex);
    gPresentationMailbox.clear();
}

superconnect::WindowsReceiverRuntimeContext receiver_runtime_context() {
    return {
        gInputHost,
        gServer,
        gVideo,
        gPresentation,
        gMirror.window_owner(),
        gWindow,
        gInspectorMailbox,
        post_presentation,
        &gPairingPrompt,
    };
}

bool drain_presentation() {
    std::deque<superconnect::ReceiverPresentationEvent> events;
    {
        std::scoped_lock lock(gPresentationMutex);
        events.swap(gPresentationMailbox);
    }
    if (!gPresentation) return false;
    bool changed = false;
    for (const auto& event : events) {
        const auto before = gPresentation->snapshot().generation;
        const auto result = gPresentation->apply(event);
        if (result.accepted && before != gPresentation->snapshot().generation) ++gSourceIntentRevision;
        changed = result.changed || changed;
        if (result.accepted && gInputHost
            && superconnect::windows_should_reproject_native_input(event.fact)) {
            const auto inputResult = gPresentation->apply({
                superconnect::windows_input_presentation_fact(gInputHost->state()), event.generation,
            });
            changed = inputResult.changed || changed;
        }
    }
    return changed;
}

void release_remote_input(std::string_view reason) {
    if (gInputHost) gInputHost->release(std::string(reason));
}

void refresh_windows() {
    if (!gPresentation) return;
    gHome.refresh(gPresentation->snapshot(), gSourceController
        ? gSourceController->snapshot().state : superconnect::WindowsSourceRuntimeState::idle,
        gSourceController && gSourceController->source_active());
    gMirror.refresh();
}

void reconcile_roles() {
    if (gReceiverStopCompleted.exchange(false)) {
        auto runtime = receiver_runtime_context();
        superconnect::reset_windows_receiver_after_stop_async(
            gMirror.hwnd(), runtime, gReceiverStopWorker, clear_presentation_mailbox);
        if (gSourceController) gSourceController->receiver_stopped();
    }

    if (gSourceController && gSourceController->needs_receiver_stopped()
        && !gServer && !gReceiverStopWorker.joinable()) {
        gSourceController->receiver_stopped();
    }
    const bool sourceBlocksReceiver = gSourceController
        && gSourceController->blocks_receiver_start();
    if (sourceBlocksReceiver && gServer
        && !gReceiverStopWorker.joinable()) {
        auto runtime = receiver_runtime_context();
        static_cast<void>(superconnect::begin_windows_receiver_stop_async(
            runtime,
            gReceiverStopWorker,
            [] {
                gReceiverStopCompleted.store(true);
                if (const HWND current = gWindow.load(); current != nullptr) {
                    PostMessageW(current, kReceiverStoppedMessage, 0, 0);
                }
            }
        ));
    }
    if (gSourceController) gSourceController->update_controls();
    if (!sourceBlocksReceiver && !gReceiverStopWorker.joinable()) {
        auto runtime = receiver_runtime_context();
        superconnect::start_windows_receiver_if_ready(gMirror.hwnd(), runtime);
    }
    refresh_windows();
}

LRESULT CALLBACK window_proc(HWND window, UINT message, WPARAM wParam, LPARAM lParam) {
    LRESULT colorResult = 0;
    if (gHome.control_color(message, reinterpret_cast<HDC>(wParam),
                            reinterpret_cast<HWND>(lParam), colorResult)) return colorResult;
    switch (message) {
    case WM_CREATE: {
        gWindow.store(window);
        if (!gHome.create(window) || !gMirror.create(receiver_runtime_context, [] {
            if (gServer) gServer->stop_current_peer();
        })) return -1;
        const auto& composition = superconnect::windows_product_composition();
        gPresentation = std::make_unique<superconnect::RustReceiverPresentation>(
            composition.supportsInputReturn);
        if (!gPresentation->available()) {
            gPresentation.reset();
            gWindow.store(nullptr);
            return -1;
        }
        superconnect::WindowsSourceRuntimeCallbacks sourceCallbacks;
        sourceCallbacks.onState = [](superconnect::WindowsSourceRuntimeState) {
            post_source_changed();
        };
        sourceCallbacks.onIdle = post_source_changed;
        gSourceRuntime = superconnect::make_windows_source_product_runtime(
            std::move(sourceCallbacks));
        if (!gSourceRuntime) {
            gPresentation.reset();
            gWindow.store(nullptr);
            return -1;
        }
        gSourceController = std::make_unique<superconnect::WindowsSourceController>(
            *gSourceRuntime);
        if (!gSourceController->create_controls(gHome.send_panel())) {
            gSourceController.reset();
            gSourceRuntime.reset();
            gPresentation.reset();
            gWindow.store(nullptr);
            return -1;
        }
        reconcile_roles();
        WTSRegisterSessionNotification(window, NOTIFY_FOR_THIS_SESSION);
        return 0;
    }
    case WM_DRAWITEM:
        if (lParam && gHome.draw_button(*reinterpret_cast<DRAWITEMSTRUCT*>(lParam))) return TRUE;
        break;
    case WM_THEMECHANGED:
    case WM_SETTINGCHANGE:
    case WM_SYSCOLORCHANGE:
        gHome.theme_changed();
        break;
    case WM_COMMAND:
        if (LOWORD(wParam) == superconnect::WindowsDeviceHome::stopCurrentCommand && HIWORD(wParam) == BN_CLICKED) {
            ++gSourceIntentRevision;
            gPairingPrompt.dismiss();
            release_remote_input("user_stop");
            if (gSourceController) gSourceController->request_stop();
            if (gServer && gVideo) {
                if (const auto generation = gServer->ready_generation())
                    static_cast<void>(gVideo->end_session(*generation));
            }
            if (gMirror.hwnd()) SendMessageW(gMirror.hwnd(), WM_CLOSE, 0, 0);
            reconcile_roles();
            return 0;
        }
        if (LOWORD(wParam) == superconnect::WindowsSourceView::stopControl && HIWORD(wParam) == BN_CLICKED) {
            ++gSourceIntentRevision;
            if (gSourceController) gSourceController->request_stop();
            reconcile_roles();
            return 0;
        }
        if (LOWORD(wParam) == superconnect::WindowsDeviceHome::mirrorCommand) { gMirror.show(); return 0; }
        if (gHome.command(LOWORD(wParam))) {
            if (gSourceController) gSourceController->layout_controls();
            return 0;
        }
        if (gRolePromptOpen || gClosePromptOpen) return 0;
        if (LOWORD(wParam) == superconnect::WindowsDeviceHome::forgetAllCommand && HIWORD(wParam) == BN_CLICKED) {
            const auto revision = gSourceIntentRevision;
            gClosePromptOpen = true;
            const auto answer = MessageBoxW(window,
                L"将停止当前会话、清除本机保存的所有配对记录并退出。请先关闭其他正在运行的 Superconnect。\n\n重新连接需要再次配对，可能也需在对方设备移除旧配对。确定继续？",
                L"清除配对并退出", MB_YESNO | MB_ICONWARNING | MB_DEFBUTTON2);
            gClosePromptOpen = false;
            if (answer != IDYES || revision != gSourceIntentRevision || !IsWindow(window)) return 0;
            gForgetTrustedOnExit = true;
            release_remote_input("trust_revoked");
            if (gServer) gServer->stop_current_peer();
            DestroyWindow(window);
            return 0;
        }
        if (LOWORD(wParam) == superconnect::WindowsSourceView::shareControl
            && HIWORD(wParam) == BN_CLICKED && gSourceController && gPresentation
            && gSourceController->has_valid_share_request()
            && superconnect::windows_receiver_session_in_progress(gPresentation->snapshot())) {
            const auto generation = gPresentation->snapshot().generation;
            const auto intentRevision = gSourceIntentRevision;
            gRolePromptOpen = true;
            const auto answer = MessageBoxW(window,
                L"这台电脑正在接收画面。开始投出将断开当前接收会话。是否继续？",
                L"切换为投出本机", MB_YESNO | MB_ICONQUESTION | MB_DEFBUTTON2);
            gRolePromptOpen = false;
            if (answer != IDYES || intentRevision != gSourceIntentRevision
                || !IsWindow(window) || !gSourceController || !gPresentation) return 0;
            const auto current = gPresentation->snapshot();
            if (superconnect::windows_receiver_session_in_progress(current)
                && current.generation != generation) return 0;
        }
        if (gSourceController && gSourceController->handle_command(wParam)) {
            reconcile_roles();
            return 0;
        }
        break;
    case WM_SIZE:
        gHome.layout();
        if (gSourceController) gSourceController->layout_controls();
        return 0;
    case WM_GETMINMAXINFO: {
        auto* size = reinterpret_cast<MINMAXINFO*>(lParam);
        RECT bounds{0,0,MulDiv(720,GetDpiForWindow(window),96),MulDiv(520,GetDpiForWindow(window),96)};
        AdjustWindowRectExForDpi(&bounds,WS_OVERLAPPEDWINDOW,FALSE,0,GetDpiForWindow(window));
        size->ptMinTrackSize={bounds.right-bounds.left,bounds.bottom-bounds.top};
        MONITORINFO monitor{sizeof(MONITORINFO)};
        if (GetMonitorInfoW(MonitorFromWindow(window, MONITOR_DEFAULTTONEAREST), &monitor)) {
            const auto& work = monitor.rcWork;
            size->ptMinTrackSize.x = std::min(size->ptMinTrackSize.x, work.right - work.left);
            size->ptMinTrackSize.y = std::min(size->ptMinTrackSize.y, work.bottom - work.top);
        }
        return 0;
    }
    case WM_DPICHANGED: {
        auto* bounds = reinterpret_cast<RECT*>(lParam);
        SetWindowPos(window,nullptr,bounds->left,bounds->top,bounds->right-bounds->left,
            bounds->bottom-bounds->top,SWP_NOACTIVATE|SWP_NOZORDER);
        return 0;
    }
    case WM_DISPLAYCHANGE:
        ++gSourceIntentRevision;
        if (gSourceController) gSourceController->displays_changed();
        return 0;
    case WM_WTSSESSION_CHANGE:
        if (wParam == WTS_SESSION_LOCK || wParam == WTS_SESSION_LOGOFF) {
            ++gSourceIntentRevision;
            gPairingPrompt.dismiss();
            release_remote_input("session_lock");
            if (gSourceController) gSourceController->request_stop();
        }
        return 0;
    case WM_POWERBROADCAST:
        if (wParam == PBT_APMSUSPEND) {
            ++gSourceIntentRevision;
            gPairingPrompt.dismiss();
            release_remote_input("system_suspend");
            if (gSourceController) gSourceController->request_stop();
        }
        return TRUE;
    case superconnect::WindowsPairingPrompt::wakeMessage:
        gPairingPrompt.refresh(window);
        return 0;
    case kPresentationMessage:
        if (drain_presentation()) refresh_windows();
        return 0;
    case kSourceChangedMessage:
    case kReceiverStoppedMessage:
        reconcile_roles();
        return 0;
    case WM_ERASEBKGND: return 1;
    case WM_PRINTCLIENT:
        if (wParam) gHome.paint(reinterpret_cast<HDC>(wParam));
        return 0;
    case WM_PAINT: {
        PAINTSTRUCT paint{}; auto dc=BeginPaint(window,&paint);
        gHome.paint(dc); EndPaint(window,&paint); return 0;
    }
    case WM_CLOSE:
        ++gSourceIntentRevision;
        if (gClosePromptOpen || gRolePromptOpen) return 0;
        if (gMirror.active() || (gSourceController && gSourceController->source_active())) {
            gClosePromptOpen = true;
            const int answer=MessageBoxW(window,L"退出将停止当前投屏。确定退出？",L"退出 Superconnect",
                MB_YESNO|MB_ICONQUESTION|MB_DEFBUTTON2);
            gClosePromptOpen = false;
            if(answer!=IDYES) return 0;
        }
        release_remote_input("application_exit");
        if (gServer) gServer->stop_current_peer();
        DestroyWindow(window); return 0;
    case WM_DESTROY: {
        WTSUnRegisterSessionNotification(window);
        gWindow.store(nullptr);
        gPairingPrompt.dismiss();
        if (gSourceController) {
            gSourceController->shutdown();
            gSourceController->destroy_controls();
        }
        gSourceController.reset();
        gSourceRuntime.reset();
        gInspectorMailbox.clear(gMirror.hwnd());
        clear_presentation_mailbox();
        auto runtime = receiver_runtime_context();
        gReceiverStopCompleted.store(false);
        if (gReceiverStopWorker.joinable()) {
            superconnect::finish_windows_receiver_stop_async(runtime, gReceiverStopWorker);
        } else {
            // Destruction is the sole synchronous join boundary; no interactive UI remains.
            superconnect::stop_windows_receiver(gMirror.hwnd(), runtime);
        }
        gMirror.destroy(); gHome.destroy();
        gPresentation.reset();
        if (gForgetTrustedOnExit) {
            // Every Source/Receiver worker and authenticator is gone before persistent trust changes.
            bool cleared = false;
            try {
                const auto& composition = superconnect::windows_product_runtime_composition();
                cleared = composition.peerCredentialDirectory
                    && superconnect::WindowsPeerSecretStore(composition.peerCredentialDirectory).forget_all();
            } catch (...) {}
            if (!cleared) MessageBoxW(nullptr,
                L"当前会话已停止，但未能清除全部配对记录。请关闭其他 Superconnect 实例，重新打开应用后再从设置中清除配对。",
                L"配对记录未完全清除", MB_OK | MB_ICONERROR);
            gForgetTrustedOnExit = false;
        }
        PostQuitMessage(0);
        return 0;
    }
    default:
        return DefWindowProcW(window, message, wParam, lParam);
    }
    return DefWindowProcW(window, message, wParam, lParam);
}

}  // namespace

LRESULT CALLBACK superconnect::windows_receiver_window_proc(
    HWND window,
    UINT message,
    WPARAM wParam,
    LPARAM lParam
) {
    return window_proc(window, message, wParam, lParam);
}

#endif
