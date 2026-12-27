#pragma once

namespace superconnect {
// A TCP loopback address may belong to an emulator or forwarder. It is not an
// explicit trusted-local channel; every product TCP peer must authenticate.
inline constexpr bool windows_receiver_tcp_trusted_local(bool /*loopbackPeer*/) noexcept {
    return false;
}
}  // namespace superconnect

#ifdef _WIN32

#include "core/input_codec.hpp"
#include "core/receiver_session.hpp"
#include "win/windows_phone_control_binding.hpp"
#include "core/rust_admission.hpp"
#include "listener/listener_lifecycle_driver.hpp"
#include "presentation/receiver_presentation.hpp"
#include "superconnect_transport.h"

#include <atomic>
#include <chrono>
#include <cstddef>
#include <condition_variable>
#include <cstdint>
#include <deque>
#include <functional>
#include <memory>
#include <mutex>
#include <optional>
#include <string>
#include <thread>
#include <vector>

namespace superconnect {

// Valid only on the listener thread while the current enrollment callback runs.
struct WindowsPairingWindow final {
    std::chrono::steady_clock::time_point deadline{};
    std::function<bool()> current;

    [[nodiscard]] bool valid() const {
        return current && current() && std::chrono::steady_clock::now() < deadline;
    }
};

struct WindowsReceiverCallbacks {
    std::function<void(ReceiverPresentationEvent)> onPresentation;
    std::function<void(std::string)> onLog;
    std::function<void(std::uint64_t generation, const VideoConfig&)> onVideoConfig;
    std::function<void(
        std::uint64_t generation,
        std::vector<std::uint8_t>,
        bool keyframe,
        std::uint64_t sourceFrameId,
        std::uint64_t streamEpoch
    )> onVideoFrame;
    std::function<ReceiverMediaRecoveryArmResult(
        std::uint64_t generation,
        const ReceiverMediaRecoveryIdentity&
    )> onRecoveryAnchor;
    /// Only an authenticated, capability-committed active owner is reported.
    std::function<void(std::uint64_t generation)> onDisconnected;
    std::function<void(WindowsPairingWindow)> onPairingWindow;
};

/// Single-active-client Rust TCP adapter. Reads and the existing single outbound scheduler use
/// dedicated threads; Hook/UI callers only encode and enqueue. Pointer movements are coalesced while
/// control, clicks and key edges retain FIFO order.
class WindowsReceiverServer {
public:
    using ListenerGate = std::function<bool()>;

    WindowsReceiverServer(
        std::string peerId,
        std::string deviceName,
        ReceiverCaps caps,
        std::uint64_t authorizedCapabilities,
        capability_intent_profile_v2_wire::CapabilityIntentProfileV2Axes
            capabilityIntentProductProfile,
        WindowsReceiverCallbacks callbacks,
        std::shared_ptr<ReceiverAuthenticator> authenticator,
        ListenerGate listenerGate
    );
    ~WindowsReceiverServer();

    WindowsReceiverServer(const WindowsReceiverServer&) = delete;
    WindowsReceiverServer& operator=(const WindowsReceiverServer&) = delete;

    bool start(std::uint16_t port, bool loopbackOnly = false);
    void stop();
    void stop_current_peer();
    bool send_input(const InputEvent& event);
    bool send_input_reset(std::string reason);
    [[nodiscard]] WindowsPeerControlSnapshot control_snapshot() const;
    bool send_phone_input(std::uint64_t generation, const InputEvent& event);
    void send_phone_reset(std::uint64_t generation, std::uint64_t resetId,
        std::string reason, std::function<void(bool)> completion);
    bool legacy_input_allowed() const;
    bool request_keyframe(std::uint64_t generation);
    bool complete_media_recovery(
        std::uint64_t generation,
        const ReceiverMediaRecoveryIdentity& identity,
        ReceiverMediaRecoveryStage stage
    );
    void publish_receiver_progress(
        std::uint64_t generation,
        std::uint64_t decoderGeneration,
        const ScReceiverProgressSnapshotV1& snapshot,
        bool awaitingKeyframe
    );
    bool connected() const noexcept;
    std::optional<std::uint64_t> ready_generation() const noexcept;

private:
    enum class OutboundClass : std::uint8_t {
        reliable,
        pointerMotion,
        receiverProgress,
    };

    struct FinalAckCompletion {
        std::uint64_t operation = 0;
        std::uint64_t generation = 0;
        std::mutex mutex;
        std::condition_variable ready;
        bool completed = false;
        bool success = false;
        std::function<void(bool)> onComplete;
    };

    struct Outbound {
        ScTransportStreamHandleV1* stream = nullptr;
        std::vector<std::uint8_t> bytes;
        OutboundClass classification = OutboundClass::reliable;
        std::shared_ptr<FinalAckCompletion> completion;
    };

    void listener_loop(std::stop_token token);
    void start_listener_effect(ListenerRoute route, std::uint64_t endpoint, std::uint64_t attempt);
    void stop_listener_effect(ListenerRoute route, std::uint64_t attempt);
    void arm_listener_timer(ListenerRoute route, std::uint64_t token, std::uint64_t delayMs);
    void cancel_listener_timer(ListenerRoute route, std::uint64_t token);
    void publish_listener_status(const ScListenerLifecycleEffectV1& effect);
    void fail_listener_closed();
    void listener_transport_failed();
    void accept_ready_client(
        ScTransportStreamHandleV1* stream,
        const ScTransportEndpointV1& remote
    );
    void writer_loop(std::stop_token token);
    struct AdmissionOutcome {
        bool applied = false;
        bool claimed = false;
        bool rejected = false;
        bool closeRequested = false;
        bool pendingReleased = false;
        bool activeReleased = false;
    };

    void run_client(
        ScTransportStreamHandleV1* stream,
        const ScTransportEndpointV1& remote,
        std::uint64_t owner
    );
    std::uint64_t allocate_owner() noexcept;
    AdmissionOutcome apply_admission(
        std::uint32_t kind,
        std::uint64_t owner,
        std::uint64_t token = 0
    );
    AdmissionOutcome execute_admission_effects(const RustAdmissionEffects& effects);
    bool begin_admission(std::uint64_t owner);
    bool pairing_prompt(std::uint64_t owner);
    bool claim_admission(std::uint64_t owner);
    bool handshake_timed_out(std::uint64_t owner);
    void release_admission(std::uint64_t owner);
    bool enqueue(
        ScTransportStreamHandleV1* stream,
        std::vector<std::uint8_t> bytes,
        OutboundClass classification,
        std::shared_ptr<FinalAckCompletion> completion = nullptr
    );
    bool send_reliable_and_wait(
        ScTransportStreamHandleV1* stream,
        std::vector<std::uint8_t> bytes,
        std::uint64_t operation,
        std::uint64_t generation
    );
    static void complete_outbound(Outbound& item, bool success);
    void flush_for(ScTransportStreamHandleV1* stream);
    static void shutdown_stream(ScTransportStreamHandleV1* stream) noexcept;
    static bool is_loopback(const ScTransportEndpointV1& address);
    void log(std::string message) const;
    void present(
        ReceiverPresentationFact fact,
        std::uint64_t generation = 0,
        std::uint32_t first = 0,
        std::uint32_t second = 0,
        bool flag = false
    ) const;

    std::string peerId_;
    std::string deviceName_;
    ReceiverCaps caps_;
    std::uint64_t authorizedCapabilities_ = 0;
    capability_intent_profile_v2_wire::CapabilityIntentProfileV2Axes
        capabilityIntentProductProfile_{};
    WindowsReceiverCallbacks callbacks_;
    std::shared_ptr<ReceiverAuthenticator> authenticator_;
    ListenerGate listenerGate_;
    RustAdmission admission_;

    // Admission is owned and called serially by listenerThread_. Platform time is
    // retained here only to execute ArmTimer/CancelTimer effects from Rust.
    std::uint64_t nextOwner_ = 1;
    std::uint64_t timerOwner_ = 0;
    std::uint64_t timerToken_ = 0;
    std::chrono::steady_clock::time_point timerDeadline_{};

    std::atomic<bool> running_{false};
    std::atomic<bool> listenerFailed_{false};
    std::atomic<ScTransportListenerHandleV1*> listenHandle_{nullptr};
    std::atomic<ScTransportStreamHandleV1*> clientStream_{nullptr};
    std::atomic<ScTransportStreamHandleV1*> writingStream_{nullptr};
    ScTransportCancelHandleV1* listenerCancel_ = nullptr;
    std::atomic<std::uint64_t> readyGeneration_{0};
    // Accepted TCP owner exists before authentication/Ready; UI cancellation targets it.
    std::atomic<std::uint64_t> clientOwner_{0};
    std::atomic<std::uint64_t> stopPeerOwner_{0};
    std::stop_token listenerStop_;
    std::jthread listenerThread_;
    std::jthread writerThread_;

    // Only listenerThread_ calls the Rust listener reducer and owns these
    // effect-execution identities. stop() merely wakes that owner.
    std::unique_ptr<ListenerLifecycleDriver> listenerLifecycle_;
    std::uint16_t listenPort_ = 0;
    bool listenLoopbackOnly_ = false;
    std::uint64_t listenerAttempt_ = 0;
    std::uint64_t listenerTimerToken_ = 0;
    std::chrono::steady_clock::time_point listenerTimerDeadline_{};
    std::mutex listenerWaitMutex_;
    std::condition_variable_any listenerReady_;

    mutable std::mutex sessionMutex_;
    // Shared ownership lets hook/UI callers take a constant-time snapshot and enqueue
    // without waiting behind network parsing, video delivery, or a pairing prompt.
    std::shared_ptr<ReceiverSession> session_;
    std::optional<ReceiverCapabilityBinding> controlBinding_;
    std::uint64_t controlBindingOwner_ = 0;
    ScTransportStreamHandleV1* controlBindingStream_ = nullptr;

    std::mutex queueMutex_;
    std::condition_variable_any queueReady_;
    std::deque<Outbound> queue_;
    std::size_t outstandingBytes_ = 0;
    static constexpr std::size_t kSoftQueueLimit = 512;
    static constexpr std::size_t kHardQueueLimit = 2048;
    static constexpr std::size_t kSoftQueueByteLimit = 1U << 20;
    static constexpr std::size_t kHardQueueByteLimit = 2U << 20;
    static constexpr std::uint32_t kMaxPendingOwners = 4;
};

}  // namespace superconnect

#endif
