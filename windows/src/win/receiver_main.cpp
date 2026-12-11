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
#include "win/windows_activation_view.hpp"
#include "win/windows_session_inspector_mailbox.hpp"
#include "win/windows_video_pipeline.hpp"
#include "win/windows_commercial_access.hpp"
#include "win/windows_commercial_composition.hpp"
#include "win/windows_input_presentation.hpp"
#include "win/windows_product_admission.hpp"
#include "win/windows_receiver_runtime.hpp"
#include "win/windows_receiver_window.hpp"
#include "win/windows_source_controller.hpp"
#include "win/windows_source_product_runtime.hpp"
#include "win/windows_window_controller.hpp"
#include "win/windows_device_home.hpp"
#include "win/windows_mirror_window.hpp"
#include "win/windows_single_instance.hpp"
#include <wtsapi32.h>
#include <windows.h>
#include <windowsx.h>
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
constexpr UINT kConnectionLostMessage = WM_APP + 3;
constexpr UINT kCommercialChangedMessage = WM_APP + 5;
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
superconnect::WindowsActivationView gActivationView;

superconnect::WindowsSessionInspectorMailbox gInspectorMailbox;
std::atomic<HWND> gWindow{nullptr};
std::atomic<bool> gReceiverStopCompleted{false};
bool gClosePromptOpen = false;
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
    if (!PostMessageW(window, kPresentationMessage, 0, 0)) {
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
    };
}

void drain_presentation(HWND window) {
    std::deque<superconnect::ReceiverPresentationEvent> events;
    {
        std::scoped_lock lock(gPresentationMutex);
        events.swap(gPresentationMailbox);
    }
    if (!gPresentation) return;
    bool changed = false;
    for (const auto& event : events) {
        const auto result = gPresentation->apply(event);
        changed = result.changed || changed;
        if (result.accepted && gInputHost
            && superconnect::windows_should_reproject_native_input(event.fact)) {
            const auto inputResult = gPresentation->apply({
                superconnect::windows_input_presentation_fact(gInputHost->state()), event.generation,
            });
            changed = inputResult.changed || changed;
        }
    }
    if (!changed) return;
    gMirror.refresh();
    InvalidateRect(window, nullptr, TRUE);
}

void release_remote_input(std::string_view reason) {
    if (gInputHost) gInputHost->release(std::string(reason));
}

void reconcile_commercial_runtime(HWND window) {
    const bool commercialAuthorization =
        superconnect::windows_product_uses_commercial_authorization();
    superconnect::WindowsCommercialComposition* commercialComposition = nullptr;
    superconnect::EmailActivationSnapshot activation;
    superconnect::WindowsCommercialAccessSnapshot commercial;
    if (commercialAuthorization) {
        commercialComposition = &superconnect::windows_commercial_composition();
        static_cast<void>(commercialComposition->open_pending_runtime_hosted_url());
        activation = superconnect::windows_email_activation_client().snapshot();
        commercial = superconnect::windows_commercial_access().snapshot();
    }
    const bool sourceAllowed = superconnect::windows_source_product_authorized();
    const bool allowed = superconnect::windows_receiver_product_authorized();
    if (gSourceController) {
        gSourceController->on_commercial_changed(sourceAllowed);
    }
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
    if ((!allowed || sourceBlocksReceiver) && gServer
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
    if (commercialAuthorization) {
        gActivationView.update_controls(
            gHome.account_panel(),
            activation,
            commercial,
            commercialComposition->runtime_selected(),
            commercialComposition->runtime_available(),
            commercialComposition->management_runtime_available(),
            sourceAllowed,
            false);
    } else {
        gActivationView.hide_controls();
    }
    if (gSourceController) gSourceController->update_controls();
    if (allowed && !sourceBlocksReceiver && !gReceiverStopWorker.joinable()) {
        auto runtime = receiver_runtime_context();
        superconnect::start_windows_receiver_if_authorized(gMirror.hwnd(), runtime);
    }
    gHome.refresh(allowed, sourceAllowed, gPresentation ? gPresentation->snapshot() : superconnect::ReceiverPresentationSnapshot{},
        gSourceController ? gSourceController->snapshot().state : superconnect::WindowsSourceRuntimeState::idle);
    gHome.layout(); gMirror.refresh();
    InvalidateRect(window, nullptr, TRUE);
}

LRESULT CALLBACK window_proc(HWND window, UINT message, WPARAM wParam, LPARAM lParam) {
    LRESULT colorResult = 0;
    if (gHome.control_color(message, reinterpret_cast<HDC>(wParam), colorResult)) return colorResult;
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
        gActivationView.create_controls(gHome.account_panel());
        if (superconnect::windows_product_uses_commercial_authorization()) {
            static_cast<void>(
                superconnect::windows_commercial_composition().restore_cached_grant());
        }
        superconnect::WindowsSourceRuntimeCallbacks sourceCallbacks;
        sourceCallbacks.onState = [](superconnect::WindowsSourceRuntimeState) {
            post_source_changed();
        };
        sourceCallbacks.onIdle = post_source_changed;
        gSourceRuntime = superconnect::make_windows_source_product_runtime(
            std::move(sourceCallbacks));
        if (!gSourceRuntime) {
            gActivationView.destroy_controls();
            gPresentation.reset();
            gWindow.store(nullptr);
            return -1;
        }
        gSourceController = std::make_unique<superconnect::WindowsSourceController>(
            *gSourceRuntime);
        if (!gSourceController->create_controls(gHome.send_panel())) {
            gSourceController.reset();
            gSourceRuntime.reset();
            gActivationView.destroy_controls();
            gPresentation.reset();
            gWindow.store(nullptr);
            return -1;
        }
        reconcile_commercial_runtime(window);
        WTSRegisterSessionNotification(window, NOTIFY_FOR_THIS_SESSION);
        return 0;
    }
    case WM_COMMAND:
        if (LOWORD(wParam) == superconnect::WindowsDeviceHome::mirrorCommand) { gMirror.show(); return 0; }
        if (gHome.command(LOWORD(wParam))) {
            if (gSourceController) gSourceController->layout_controls();
            gActivationView.layout_controls(gHome.account_panel());
            return 0;
        }
        if (gSourceController && gSourceController->handle_command(wParam)) {
            reconcile_commercial_runtime(window);
            return 0;
        }
        if (HIWORD(wParam) == BN_CLICKED
            && superconnect::windows_product_uses_commercial_authorization()) {
            const auto control = LOWORD(wParam);
            auto& commercial = superconnect::windows_commercial_composition();
            if (gActivationView.handle_commercial_command(window, control, commercial)) {
                reconcile_commercial_runtime(window);
                return 0;
            }
        }
        break;
    case WM_ACTIVATEAPP:
        if (wParam != FALSE
            && superconnect::windows_product_uses_commercial_authorization()) {
            superconnect::windows_commercial_composition()
                .commercial_runtime_foreground_returned();
            reconcile_commercial_runtime(window);
        }
        return 0;
    case WM_COPYDATA: {
        if (!superconnect::windows_product_uses_commercial_authorization()) return FALSE;
        const auto* data = reinterpret_cast<const COPYDATASTRUCT*>(lParam);
        if (data != nullptr
            && data->dwData == superconnect::kWindowsCheckoutCopyDataId
            && data->lpData != nullptr
            && data->cbData >= sizeof(wchar_t)
            && data->cbData % sizeof(wchar_t) == 0
            && data->cbData <= 2'049 * sizeof(wchar_t)) {
            const auto* chars = static_cast<const wchar_t*>(data->lpData);
            std::size_t characterCount = data->cbData / sizeof(wchar_t);
            if (characterCount > 0 && chars[characterCount - 1] == L'\0') --characterCount;
            const std::wstring callback(chars, characterCount);
            const bool accepted = superconnect::windows_commercial_composition()
                .consume_checkout_callback_wide(callback);
            return accepted ? TRUE : FALSE;
        }
        break;
    }
    case WM_SIZE:
        gHome.layout();
        gActivationView.layout_controls(gHome.account_panel());
        if (gSourceController) gSourceController->layout_controls();
        return 0;
    case WM_GETMINMAXINFO: {
        auto* size = reinterpret_cast<MINMAXINFO*>(lParam);
        RECT bounds{0,0,MulDiv(720,GetDpiForWindow(window),96),MulDiv(520,GetDpiForWindow(window),96)};
        AdjustWindowRectExForDpi(&bounds,WS_OVERLAPPEDWINDOW,FALSE,0,GetDpiForWindow(window));
        size->ptMinTrackSize={bounds.right-bounds.left,bounds.bottom-bounds.top};
        return 0;
    }
    case WM_DPICHANGED: {
        auto* bounds = reinterpret_cast<RECT*>(lParam);
        SetWindowPos(window,nullptr,bounds->left,bounds->top,bounds->right-bounds->left,
            bounds->bottom-bounds->top,SWP_NOACTIVATE|SWP_NOZORDER);
        return 0;
    }
    case WM_WTSSESSION_CHANGE:
        if (wParam == WTS_SESSION_LOCK || wParam == WTS_SESSION_LOGOFF) {
            release_remote_input("session_lock");
            if (gSourceController) gSourceController->request_stop();
        }
        return 0;
    case WM_POWERBROADCAST:
        if (wParam == PBT_APMSUSPEND) {
            release_remote_input("system_suspend");
            if (gSourceController) gSourceController->request_stop();
        }
        return TRUE;
    case kPresentationMessage:
        drain_presentation(window);
        reconcile_commercial_runtime(window);
        return 0;
    case kCommercialChangedMessage:
        reconcile_commercial_runtime(window);
        return 0;
    case kSourceChangedMessage:
        reconcile_commercial_runtime(window);
        return 0;
    case kReceiverStoppedMessage:
        reconcile_commercial_runtime(window);
        return 0;
    case WM_ERASEBKGND: return 1;
    case WM_PAINT: {
        PAINTSTRUCT paint{}; auto dc=BeginPaint(window,&paint);
        gHome.paint(dc); EndPaint(window,&paint); return 0;
    }
    case WM_CLOSE:
        if (gClosePromptOpen) return 0;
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
        gActivationView.destroy_controls();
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
