#pragma once

#ifdef _WIN32

#include "core/rust_receiver_presentation.hpp"
#include "presentation/receiver_presentation.hpp"
#include "win/windows_input_ownership_host.hpp"
#include "win/windows_receiver_server.hpp"
#include "win/windows_session_inspector_mailbox.hpp"
#include "win/windows_video_pipeline.hpp"

#include <atomic>
#include <functional>
#include <memory>
#include <string_view>
#include <thread>

namespace superconnect {

struct WindowsReceiverRuntimeContext final {
    std::unique_ptr<WindowsInputOwnershipHost>& inputHost;
    std::unique_ptr<WindowsReceiverServer>& server;
    std::unique_ptr<WindowsVideoPipeline>& video;
    std::unique_ptr<RustReceiverPresentation>& presentation;
    std::atomic<HWND>& renderWindow;       // Mirror HWND for presentation effects.
    std::atomic<HWND>& consentOwnerWindow; // Hub HWND; null fails consent closed.
    WindowsSessionInspectorMailbox& inspectorMailbox;
    std::function<void(ReceiverPresentationEvent)> postPresentation;
};

using WindowsReceiverConsentDialog =
    std::function<int(HWND, const wchar_t*, const wchar_t*, unsigned int)>;
using WindowsReceiverApprovalCallback =
    std::function<bool(std::string_view, std::string_view)>;

[[nodiscard]] WindowsReceiverApprovalCallback make_windows_receiver_approval_callback(
    const WindowsReceiverRuntimeContext& context,
    WindowsReceiverConsentDialog showDialog = {}
);

void start_windows_receiver_if_authorized(
    HWND renderWindow,
    WindowsReceiverRuntimeContext& context
);
void stop_windows_receiver(
    HWND window,
    WindowsReceiverRuntimeContext& context
) noexcept;
[[nodiscard]] bool begin_windows_receiver_stop_async(
    WindowsReceiverRuntimeContext& context,
    std::jthread& worker,
    std::function<void()> completion
);
void finish_windows_receiver_stop_async(
    WindowsReceiverRuntimeContext& context,
    std::jthread& worker
) noexcept;
void reset_windows_receiver_after_stop_async(
    HWND window,
    WindowsReceiverRuntimeContext& context,
    std::jthread& worker,
    std::function<void()> clearPendingPresentation
) noexcept;

}  // namespace superconnect

#endif
