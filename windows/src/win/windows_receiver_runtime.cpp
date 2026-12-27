#include "win/windows_receiver_runtime.hpp"

#ifdef _WIN32

#include "product/windows_product_composition.hpp"
#include "win/cng_receiver_authenticator.hpp"
#include "win/windows_input_presentation.hpp"
#include "win/windows_product_admission.hpp"
#include "win/windows_receiver_identity.hpp"
#include "win/windows_receiver_view.hpp"

#include <windows.h>

#include <memory>
#include <string>
#include <string_view>
#include <utility>
#include <vector>

namespace superconnect {
namespace {

bool is_current_process_window(HWND window) noexcept {
    if (window == nullptr || !IsWindow(window)) return false;
    DWORD processId = 0;
    if (GetWindowThreadProcessId(window, &processId) == 0) return false;
    return processId == GetCurrentProcessId();
}

}  // namespace

WindowsReceiverApprovalCallback make_windows_receiver_approval_callback(
    const WindowsReceiverRuntimeContext& context,
    std::shared_ptr<WindowsPairingWindow> pairingWindow
) {
    auto* consentOwnerState = &context.consentOwnerWindow;
    return [consentOwnerState, prompt = context.pairingPrompt,
            pairingWindow = std::move(pairingWindow)](
               std::string_view, std::string_view peerDisplayName) {
        if (!pairingWindow || !prompt) return false;
        const auto gate = std::exchange(*pairingWindow, WindowsPairingWindow{});
        const HWND consentOwnerWindow = consentOwnerState->load();
        if (!is_current_process_window(consentOwnerWindow)) return false;
        return prompt->ask(consentOwnerWindow,
                   windows_pairing_confirmation_copy(windows_wide(peerDisplayName)), gate)
            && consentOwnerState->load() == consentOwnerWindow
            && is_current_process_window(consentOwnerWindow) && gate.valid();
    };
}

void start_windows_receiver_if_ready(
    HWND renderWindow,
    WindowsReceiverRuntimeContext& context
) {
    if (!context.presentation || context.server || !windows_product_profile_valid()
        || !is_current_process_window(renderWindow)
        || !is_current_process_window(context.consentOwnerWindow.load())) {
        return;
    }
    const auto& runtime = windows_product_runtime_composition();
    if (runtime.apiVersion != 1 || runtime.peerSettingsRegistryPath == nullptr
        || runtime.peerSettingsValueName == nullptr
        || runtime.peerCredentialDirectory == nullptr || runtime.receiverPort == 0) return;
    const std::string peerId = windows_stable_peer_id(
        runtime.peerSettingsRegistryPath, runtime.peerSettingsValueName);
    if (peerId.empty()) return;
    // Role changes move the unique_ptrs off the GUI thread. Worker callbacks
    // must never read those owner slots while they are being moved or reset.
    // Publish the stable server address once, before opening the listener.
    // All teardown paths join both workers before releasing either object.
    const auto server = std::make_shared<std::atomic<WindowsReceiverServer*>>(nullptr);
    auto* renderWindowValue = &context.renderWindow;
    auto post = context.postPresentation;
    auto* inspectorMailbox = &context.inspectorMailbox;

    if (windows_product_composition().supportsInputReturn) {
        context.inputHost = std::make_unique<WindowsInputOwnershipHost>(
            renderWindow,
            [server](const InputEvent& event) {
                auto* target = server->load();
                return target && target->send_input(event);
            },
            [server](std::string reason) {
                auto* target = server->load();
                return target && target->send_input_reset(std::move(reason));
            },
            // The host maps its capture lease to the connection owner before this callback.
            [post](std::uint64_t sessionGeneration, InputOwnershipState state) {
                if (post) post({windows_input_presentation_fact(state), sessionGeneration});
            },
            [post](std::uint64_t generation, std::uint32_t) {
                if (post) post({ReceiverPresentationFact::inputFailed, generation});
            },
            [server](std::uint64_t generation, const InputEvent& event) {
                auto* target = server->load();
                return target && target->send_phone_input(generation, event);
            },
            [server](std::uint64_t generation, std::uint64_t resetId, std::string reason,
                     std::function<void(bool)> completion) {
                if (auto* target = server->load()) {
                    target->send_phone_reset(
                        generation, resetId, std::move(reason), std::move(completion));
                } else {
                    completion(false);
                }
            }
        );
        if (!context.inputHost->available()) {
            context.inputHost.reset();
            return;
        }
    }
    context.video = std::make_unique<WindowsVideoPipeline>(
        renderWindow,
        [server](std::uint64_t generation) {
            if (auto* target = server->load()) target->request_keyframe(generation);
        },
        [post](std::uint64_t generation, const ReceiverProgressProjection& progress) {
            if (post) {
                post({
                    .fact = ReceiverPresentationFact::mediaProgress,
                    .generation = generation,
                    .first = static_cast<std::uint32_t>(progress.phase),
                    .second = static_cast<std::uint32_t>(progress.bottleneck),
                    .third = static_cast<std::uint32_t>(progress.fatalReason),
                    .revision = progress.revision,
                });
            }
        },
        [renderWindowValue, inspectorMailbox](std::uint64_t sessionGeneration,
                                              const ScReceiverProgressSnapshotV1& snapshot) {
            inspectorMailbox->post(renderWindowValue->load(), sessionGeneration, snapshot);
        },
        [server](std::uint64_t sessionGeneration,
                 std::uint64_t decoderGeneration,
                 const ScReceiverProgressSnapshotV1& snapshot,
                 bool awaitingKeyframe) {
            if (auto* target = server->load()) {
                target->publish_receiver_progress(
                    sessionGeneration, decoderGeneration, snapshot, awaitingKeyframe
                );
            }
        },
        [server](std::uint64_t sessionGeneration,
                 const ReceiverMediaRecoveryIdentity& identity,
                 ReceiverMediaRecoveryStage stage) {
            if (auto* target = server->load()) {
                static_cast<void>(target->complete_media_recovery(
                    sessionGeneration, identity, stage
                ));
            }
        },
        [post](std::uint64_t generation, bool zeroCopy) {
            if (post) {
                post({
                    .fact = zeroCopy
                        ? ReceiverPresentationFact::mediaHealthy
                        : ReceiverPresentationFact::mediaDegraded,
                    .generation = generation,
                    .flag = zeroCopy,
                    .reason = zeroCopy
                        ? ReceiverPresentationReason::none
                        : ReceiverPresentationReason::softwareVideoPath,
                });
            }
        }
    );
    auto* const video = context.video.get();
    auto pairingWindow = std::make_shared<WindowsPairingWindow>();
    WindowsReceiverCallbacks callbacks{
        .onPresentation = [post, video](ReceiverPresentationEvent event) {
            if (event.fact == ReceiverPresentationFact::sessionClosed
                || event.fact == ReceiverPresentationFact::sessionFailed) {
                static_cast<void>(video->end_session(event.generation));
            }
            if (post) post(event);
        },
        .onLog = [](std::string value) {
            const auto line = windows_wide("[Superconnect] " + value + "\n");
            OutputDebugStringW(line.c_str());
        },
        .onVideoConfig = [video](std::uint64_t generation, const VideoConfig& config) {
            video->configure(generation, config);
        },
        .onVideoFrame = [video](std::uint64_t generation,
                                std::vector<std::uint8_t> frame,
                                bool keyframe,
                                std::uint64_t sourceFrameId,
                                std::uint64_t streamEpoch) {
            video->submit(generation, std::move(frame), keyframe, sourceFrameId, streamEpoch);
        },
        .onRecoveryAnchor = [video](
            std::uint64_t generation,
            const ReceiverMediaRecoveryIdentity& identity
        ) {
            return video->begin_media_recovery(generation, identity);
        },
        .onDisconnected = [renderWindowValue, video](std::uint64_t generation) {
            static_cast<void>(video->end_session(generation));
            if (const HWND current = renderWindowValue->load(); current != nullptr) {
                PostMessageW(current, WM_APP + 3, static_cast<WPARAM>(generation), 0);
            }
        },
        .onPairingWindow = [pairingWindow](WindowsPairingWindow window) {
            *pairingWindow = std::move(window);
        },
    };
    auto authenticator = std::make_shared<CngReceiverAuthenticator>(
        peerId,
        make_windows_receiver_approval_callback(context, pairingWindow),
        runtime.peerCredentialDirectory
    );
    const auto& composition = windows_product_composition();
    context.server = std::make_unique<WindowsReceiverServer>(
        peerId,
        windows_device_name(),
        windows_receiver_caps(renderWindow),
        composition.authorizedCapabilities,
        composition.capabilityIntentProductProfile,
        std::move(callbacks), std::move(authenticator),
        windows_product_profile_valid
    );
    server->store(context.server.get());
    if (!context.server->start(runtime.receiverPort, runtime.receiverLoopbackOnly)) {
        stop_windows_receiver(renderWindow, context);
    }
}

void stop_windows_receiver(
    HWND window,
    WindowsReceiverRuntimeContext& context
) noexcept {
    if (context.inputHost) context.inputHost->shutdown();
    context.inputHost.reset();
    if (context.server) context.server->stop();
    if (context.video) context.video->stop();
    context.server.reset();
    context.video.reset();
    static_cast<void>(window);
}

bool begin_windows_receiver_stop_async(
    WindowsReceiverRuntimeContext& context,
    std::jthread& worker,
    std::function<void()> completion
) {
    if (worker.joinable() || !context.server) return false;
    if (context.pairingPrompt) context.pairingPrompt->dismiss();
    if (context.inputHost) context.inputHost->shutdown();
    context.inputHost.reset();
    auto server = std::move(context.server);
    auto video = std::move(context.video);
    worker = std::jthread([
        server = std::move(server), video = std::move(video),
        completion = std::move(completion)
    ]() mutable {
        server->stop();
        if (video) video->stop();
        server.reset();
        video.reset();
        if (completion) completion();
    });
    return true;
}

void finish_windows_receiver_stop_async(
    WindowsReceiverRuntimeContext& context,
    std::jthread& worker
) noexcept {
    if (worker.joinable()) worker.join();
    static_cast<void>(context);
}

void reset_windows_receiver_after_stop_async(
    HWND window,
    WindowsReceiverRuntimeContext& context,
    std::jthread& worker,
    std::function<void()> clearPendingPresentation
) noexcept {
    finish_windows_receiver_stop_async(context, worker);
    if (clearPendingPresentation) clearPendingPresentation();
    context.inspectorMailbox.clear(window);
    context.presentation = std::make_unique<RustReceiverPresentation>(
        windows_product_composition().supportsInputReturn);
    if (!context.presentation->available()) context.presentation.reset();
}

}  // namespace superconnect

#endif
