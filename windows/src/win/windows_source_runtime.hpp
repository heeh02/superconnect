#pragma once

#ifdef _WIN32

#include <winsock2.h>

#include "core/rust_connection_recovery.hpp"
#include "core/rust_source_lifecycle.hpp"
#include "core/source_session.hpp"
#include "win/mf_h264_source_encoder.hpp"
#include "win/windows_source_capture.hpp"
#include "win/windows_source_handshake_deadline.hpp"
#include "win/windows_source_pacing.hpp"
#include "win/windows_source_picker.hpp"
#include "win/windows_source_transport.hpp"

#include <windows.h>

#include <atomic>
#include <chrono>
#include <condition_variable>
#include <cstdint>
#include <deque>
#include <functional>
#include <memory>
#include <mutex>
#include <optional>
#include <span>
#include <string>
#include <thread>
#include <unordered_map>
#include <vector>

namespace superconnect {

enum class WindowsSourceRuntimeState : std::uint8_t {
    idle,
    selecting,
    connecting,
    authenticating,
    ready,
    streaming,
    recovering,
    stopping,
    terminal,
};

struct WindowsSourceMonitorSelection final {
    HMONITOR monitor = nullptr;
    std::uint32_t width = 0;
    std::uint32_t height = 0;
    DXGI_MODE_ROTATION rotation = DXGI_MODE_ROTATION_IDENTITY;
    std::wstring deviceName;
    bool operator==(const WindowsSourceMonitorSelection&) const = default;

    // BGRA -> NV12 requires complete 2x2 chroma blocks. The UI must make the
    // same decision as the worker before asking the receiver to shut down.
    [[nodiscard]] bool supported() const noexcept {
        return monitor != nullptr && width >= 2 && height >= 2
            && (width % 2) == 0 && (height % 2) == 0
            && (rotation == DXGI_MODE_ROTATION_IDENTITY
                || rotation == DXGI_MODE_ROTATION_ROTATE90
                || rotation == DXGI_MODE_ROTATION_ROTATE180
                || rotation == DXGI_MODE_ROTATION_ROTATE270);
    }
};

struct WindowsSourceShareIntent final {
    WindowsSourceEndpoint endpoint;
    WindowsSourceMonitorSelection monitor;
    // Picker targets have no monitor handle. Keep their exact item and the
    // agreed encoder geometry together through the receiver-stop barrier.
    std::shared_ptr<WindowsSourcePicker> picked;
    [[nodiscard]] bool target_valid() const noexcept {
        if (!picked) return monitor.supported();
        if (monitor.monitor || !monitor.deviceName.empty()
            || monitor.rotation != DXGI_MODE_ROTATION_IDENTITY || !picked->available()) return false;
        const auto size = picked->size();
        return size.valid() && monitor.width == size.encoded_width()
            && monitor.height == size.encoded_height();
    }
};

struct WindowsSourceRuntimeSnapshot final {
    WindowsSourceRuntimeState state = WindowsSourceRuntimeState::idle;
    std::uint64_t generation = 0;
    std::uint64_t streamEpoch = 0;
    std::uint32_t lifecyclePhase = 0;
    std::uint32_t recoveryPhase = 0;
    bool sourceStartQueued = false;
    bool transportRunning = false;
    bool encoderRunning = false;
    bool captureRunning = false;
};

class WindowsSourceSessionPort {
public:
    virtual ~WindowsSourceSessionPort() = default;
    virtual void start() = 0;
    virtual void stop() = 0;
    virtual void transport_opened(std::uint64_t operation) = 0;
    virtual void transport_closed() = 0;
    virtual void transport_failed() = 0;
    virtual void handshake_timer_fired(std::uint64_t token) = 0;
    virtual void ingest(std::span<const std::uint8_t> bytes) = 0;
    [[nodiscard]] virtual bool records_active() const noexcept = 0;
    [[nodiscard]] virtual bool can_accept_video() const noexcept = 0;
    [[nodiscard]] virtual bool send_video(
        std::span<const std::uint8_t> annexB,
        std::uint64_t sourceFrameId,
        std::uint32_t captureTimeMs,
        bool keyframe
    ) = 0;
};

using WindowsSourceSessionFactory = std::function<std::unique_ptr<WindowsSourceSessionPort>(
    std::string,
    std::string,
    SourceVideoConfig,
    std::shared_ptr<SourceAuthenticator>,
    SourceSessionCallbacks,
    std::uint64_t
)>;

/// Optional effect seams keep the runtime testable without invoking WGC, Media Foundation or a
/// real endpoint. Empty seams are bound to the Windows native owners in the runtime constructor.
struct WindowsSourceRuntimeEffects final {
    std::function<bool(
        const WindowsSourceEndpoint&,
        WindowsSourceTransportIdentity,
        WindowsSourceTransportCallbacks
    )> startTransport;
    std::function<bool(
        WindowsSourceTransportIdentity,
        std::uint64_t,
        std::vector<std::uint8_t>
    )> writeTransport;
    std::function<void()> stopTransport;
    std::function<bool(
        const MfH264SourceEncoderConfig&,
        std::uint64_t,
        MfH264SourceEncoder::OutputCallback,
        MfH264SourceEncoder::TerminalCallback
    )> startEncoder;
    std::function<bool(
        ID3D11Texture2D*,
        std::uint64_t,
        std::int64_t,
        DXGI_MODE_ROTATION
    )> submitEncoderFrame;
    std::function<bool()> requestKeyframe;
    std::function<void()> stopEncoder;
    std::function<bool(
        HMONITOR,
        std::uint64_t,
        WindowsSourceCapture::FrameCallback,
        WindowsSourceCapture::TerminalCallback
    )> startCapture;
    std::function<void()> stopCapture;
    WindowsSourceSessionFactory makeSession;
};

struct WindowsSourceRuntimeCallbacks final {
    std::function<void(WindowsSourceRuntimeState)> onState;
    std::function<void()> onIdle;
    std::function<void(std::string)> onLog;
    std::function<void(const MfH264EncoderReport&)> onEncoderPath;
};

struct WindowsSourceRuntimeConfig final {
    std::string localPeerId;
    std::string deviceName;
    SourceVideoConfig videoConfig;
    std::shared_ptr<SourceAuthenticator> authenticator;
    WindowsSourceRuntimeCallbacks callbacks;
    WindowsSourceRuntimeEffects effects;
    std::uint64_t firstLifecycleGeneration = 1;
    std::uint64_t firstRecoveryRequestId = 1;
    std::uint64_t recoveryWindowMs = 120'000;
    bool preferHardwareEncoder = true;
};

/// Single-owner Source product runtime. Only its worker calls SourceSession, lifecycle/recovery,
/// socket stop, WGC drain and encoder drain; UI methods only enqueue bounded typed intents.
class WindowsSourceRuntime final {
public:
    explicit WindowsSourceRuntime(WindowsSourceRuntimeConfig config);
    ~WindowsSourceRuntime();

    WindowsSourceRuntime(const WindowsSourceRuntime&) = delete;
    WindowsSourceRuntime& operator=(const WindowsSourceRuntime&) = delete;

    [[nodiscard]] bool share(const WindowsSourceShareIntent& intent, bool receiverStopped);
    [[nodiscard]] bool stop();
    void shutdown() noexcept;
    [[nodiscard]] WindowsSourceRuntimeSnapshot snapshot() const noexcept;

private:
    enum class StopMode : std::uint8_t { user, recover, terminal };
    enum class EventType : std::uint8_t {
        share,
        stop,
        shutdown,
        transportConnected,
        transportBytes,
        transportWriteCompleted,
        transportClosed,
        queueOverflow,
        sessionReady,
        sessionStreaming,
        sessionState,
        sessionCloseTransport,
        sessionKeyframe,
        captureFrame,
        captureTerminal,
        encoderTerminal,
        encoderFrame,
        timer,
    };

    struct Event final {
        EventType type = EventType::shutdown;
        WindowsSourceShareIntent intent;
        WindowsSourceTransportIdentity transport;
        std::uint64_t operation = 0;
        std::uint64_t token = 0;
        std::uint64_t generation = 0;
        std::uint32_t reason = 0;
        bool receiverStopped = false;
        bool success = false;
        SourceSessionState sessionState = SourceSessionState::idle;
        WindowsSourceFrame capture;
        MfH264EncodedFrame encoded;
        std::vector<std::uint8_t> bytes;
    };

    enum class PendingWriteKind : std::uint8_t { control, media };

    struct PendingWrite final {
        WindowsSourceTransportIdentity identity;
        SourceSessionCallbacks::WriteCompletion completion;
        PendingWriteKind kind = PendingWriteKind::control;
    };

    struct RuntimeTimer final {
        enum class Kind : std::uint8_t { recovery, handshake, media };
        Kind kind = Kind::recovery;
        std::uint64_t token = 0;
        std::chrono::steady_clock::time_point deadline{};
    };

    [[nodiscard]] bool post(Event event);
    void worker_loop(std::stop_token token);
    void dispatch(Event event);
    void handle_share(const WindowsSourceShareIntent& intent, bool receiverStopped);
    void handle_transport_connected(const WindowsSourceTransportIdentity& identity);
    void handle_transport_bytes(
        const WindowsSourceTransportIdentity& identity,
        std::vector<std::uint8_t> bytes
    );
    void handle_transport_write(
        const WindowsSourceTransportIdentity& identity,
        std::uint64_t operation,
        bool success
    );
    void handle_transport_closed(const WindowsSourceTransportIdentity& identity);
    void handle_session_ready();
    void handle_capture(WindowsSourceFrame frame);
    void handle_encoded(MfH264EncodedFrame frame);
    void handle_timer(std::uint64_t token, RuntimeTimer::Kind kind);
    void begin_attempt(const RustConnectionRecoveryEffect& effect);
    void begin_stop(StopMode mode);
    void finish_stop();
    void apply_recovery(RustConnectionRecoveryEffects& effects, bool allowSameEndpoint = true);
    void set_state(WindowsSourceRuntimeState state);
    void log(std::string message);
    [[nodiscard]] bool active_transport(
        const WindowsSourceTransportIdentity& identity
    ) const noexcept;
    [[nodiscard]] bool valid_intent(const WindowsSourceShareIntent& intent) const noexcept;
    [[nodiscard]] std::uint64_t endpoint_id(
        const WindowsSourceEndpoint& endpoint
    ) const noexcept;
    void install_default_effects();
    [[nodiscard]] SourceSessionCallbacks make_source_callbacks();
    [[nodiscard]] WindowsSourceTransportCallbacks make_transport_callbacks();
    void publish_snapshot();
    void arm_recovery_timer(const RustConnectionRecoveryEffect& effect);
    void cancel_timer(std::uint64_t token);
    void complete_pending_writes(bool success);
    void handle_media_write_completed(bool success);
    void submit_pending_raw_frame();
    void clear_media_backpressure() noexcept;

    WindowsSourceRuntimeConfig config_;
    WindowsSourceRuntimeEffects effects_;
    std::unique_ptr<WindowsSourceTransport> transport_;
    std::unique_ptr<WindowsSourceCapture> capture_;
    std::unique_ptr<MfH264SourceEncoder> encoder_;
    RustSourceLifecycle lifecycle_;
    std::unique_ptr<RustConnectionRecovery> recovery_;
    std::unique_ptr<WindowsSourceSessionPort> session_;
    std::mutex queueMutex_;
    std::condition_variable_any queueReady_;
    std::deque<Event> queue_;
    std::jthread worker_;
    mutable std::mutex snapshotMutex_;
    WindowsSourceRuntimeSnapshot snapshot_;
    std::optional<WindowsSourceShareIntent> intent_;
    std::optional<WindowsSourceTransportIdentity> activeTransport_;
    std::unordered_map<std::uint64_t, PendingWrite> pendingWrites_;
    std::optional<RuntimeTimer> recoveryTimer_;
    std::optional<RuntimeTimer> retryTimer_;
    std::optional<WindowsSourceHandshakeDeadline> handshakeTimer_;
    std::uint64_t endpointId_ = 0;
    std::uint64_t activeAttempt_ = 0;
    std::uint64_t recoverySession_ = 0;
    std::uint64_t activeGeneration_ = 0;
    std::uint64_t nextPathGeneration_ = 1;
    std::uint64_t nextStreamEpoch_ = 1;
    std::uint64_t nextWriteOperation_ = 1;
    StopMode stopMode_ = StopMode::user;
    bool stopInFlight_ = false;
    std::atomic<bool> shutdownRequested_{false};
    std::atomic<bool> overflowTerminal_{false};
    static constexpr std::size_t kMaximumQueuedEvents = 128;
    bool transportStarted_ = false;
    bool encoderStarted_ = false;
    bool captureStarted_ = false;
    bool encoderFrameInFlight_ = false;
    bool mediaWriteInFlight_ = false;
    bool mediaWriteAdmission_ = false;
    WindowsSourcePacing pacing_;
    std::optional<WindowsSourceFrame> pendingRawFrame_;
    std::optional<RustConnectionRecoveryEffect> pendingDial_;
};

}  // namespace superconnect

#endif
