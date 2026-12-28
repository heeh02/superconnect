#include "win/windows_source_controller.hpp"
#include "win/windows_source_runtime.hpp"

#ifdef _WIN32

#include <windows.h>
#include <objbase.h>

#include <atomic>
#include <chrono>
#include <condition_variable>
#include <cstdint>
#include <deque>
#include <functional>
#include <iostream>
#include <memory>
#include <mutex>
#include <semaphore>
#include <span>
#include <stdexcept>
#include <string_view>
#include <thread>
#include <utility>
#include <vector>

namespace {

using namespace std::chrono_literals;
using superconnect::MfH264EncodedFrame;
using superconnect::SourceSessionCallbacks;
using superconnect::WindowsSourceCapture;
using superconnect::WindowsSourceEndpoint;
using superconnect::WindowsSourceFrame;
using superconnect::WindowsSourceRuntime;
using superconnect::WindowsSourceRuntimeConfig;
using superconnect::WindowsSourceSessionPort;
using superconnect::WindowsSourceShareIntent;
using superconnect::WindowsSourceTransportCallbacks;
using superconnect::WindowsSourceTransportIdentity;

struct Harness;

class FakeSourceSession final : public WindowsSourceSessionPort {
public:
    FakeSourceSession(
        Harness& harness,
        SourceSessionCallbacks callbacks,
        std::uint64_t generation
    );
    ~FakeSourceSession() override;

    void start() override;
    void stop() override {}
    void transport_opened(std::uint64_t operation) override;
    void transport_closed() override {}
    void transport_failed() override {}
    void handshake_timer_fired(std::uint64_t) override {}
    void ingest(std::span<const std::uint8_t>) override {}
    [[nodiscard]] bool records_active() const noexcept override {
        return recordsActive_.load();
    }
    [[nodiscard]] bool can_accept_video() const noexcept override {
        return records_active() && !mediaWritePending_.load();
    }
    [[nodiscard]] bool send_video(
        std::span<const std::uint8_t>,
        std::uint64_t,
        std::uint32_t,
        bool
    ) override;

    void signal_keyframe() { if (callbacks_.onRequestKeyframe) callbacks_.onRequestKeyframe(1); }
    void signal_ready() { if (callbacks_.onReady) callbacks_.onReady(); }
    void signal_progress(const ScReceiverProgressWireV1& progress) {
        if (callbacks_.onReceiverProgress) callbacks_.onReceiverProgress(progress);
    }
    void signal_state(superconnect::SourceSessionState state) {
        if (callbacks_.onState) callbacks_.onState(state);
    }
    void set_records_active(bool active) { recordsActive_.store(active); }

private:
    Harness& harness_;
    SourceSessionCallbacks callbacks_;
    std::uint64_t generation_ = 0;
    std::atomic<bool> recordsActive_{false};
    std::atomic<bool> mediaWritePending_{false};
};

struct Harness final {
    std::mutex mutex;
    std::condition_variable changed;
    FakeSourceSession* session = nullptr;
    WindowsSourceTransportIdentity transportIdentity{};
    std::function<void(WindowsSourceTransportIdentity)> onConnected;
    std::function<void(WindowsSourceTransportIdentity, std::uint64_t, bool)> onWriteCompleted;
    std::function<void(WindowsSourceTransportIdentity)> onClosed;
    std::function<void(WindowsSourceFrame)> capture;
    std::function<void(std::uint64_t)> captureTerminal;
    superconnect::MfH264SourceEncoder::TerminalCallback encoderTerminal;
    std::function<void(MfH264EncodedFrame)> encoder;
    std::uint64_t encoderGeneration = 0;
    std::deque<std::uint64_t> pendingWrites;
    std::atomic<int> pendingWriteCount{0};
    std::vector<SourceSessionCallbacks> staleSessionCallbacks;
    std::vector<std::uint64_t> encoderFrameIds;
    std::vector<std::uint8_t> encoderNalTypes;
    std::vector<std::uint64_t> encodedFrameIds;
    std::vector<std::uint8_t> encodedNalTypes;
    std::vector<std::uint64_t> videoFrameIds;
    std::vector<std::uint8_t> videoNalTypes;
    std::vector<std::uint8_t> videoKeyframes;

    std::atomic<int> transportStarts{0};
    std::atomic<std::uint16_t> expectedEndpointPort{8888};
    std::atomic<std::uint16_t> lastEndpointPort{0};
    std::atomic<int> encoderStarts{0};
    std::atomic<int> captureStarts{0};
    std::atomic<int> transportStops{0};
    std::atomic<int> encoderStops{0};
    std::atomic<int> captureStops{0};
    std::atomic<int> writeCompletions{0};
    std::atomic<int> mediaWriteCompletions{0};
    std::atomic<int> captureCallbacks{0};
    std::atomic<int> encoderSubmissions{0};
    std::atomic<int> videoSends{0};
    std::atomic<bool> prematureSubmit{false};
    std::atomic<bool> captureOnMta{false};
    std::atomic<bool> streaming{false};
    std::atomic<bool> idle{false};
    std::atomic<int> idleNotifications{0};
    std::atomic<int> keyframeRequests{0};

    void notify() { changed.notify_all(); }

    void complete_write() {
        std::function<void(WindowsSourceTransportIdentity, std::uint64_t, bool)> completion;
        WindowsSourceTransportIdentity identity{};
        std::uint64_t operation = 0;
        {
            std::scoped_lock lock(mutex);
            completion = onWriteCompleted;
            identity = transportIdentity;
            if (!pendingWrites.empty()) {
                operation = pendingWrites.front();
                pendingWrites.pop_front();
                pendingWriteCount.fetch_sub(1);
            }
        }
        if (completion && operation != 0) completion(identity, operation, true);
    }
};

FakeSourceSession::FakeSourceSession(
    Harness& harness,
    SourceSessionCallbacks callbacks,
    std::uint64_t generation
) : harness_(harness), callbacks_(std::move(callbacks)), generation_(generation) {
    std::scoped_lock lock(harness_.mutex);
    harness_.session = this;
}

FakeSourceSession::~FakeSourceSession() {
    std::scoped_lock lock(harness_.mutex);
    harness_.staleSessionCallbacks.push_back(callbacks_);
    if (harness_.session == this) harness_.session = nullptr;
}

void FakeSourceSession::start() {
    if (!callbacks_.openTransport(1)) harness_.notify();
}

void FakeSourceSession::transport_opened(std::uint64_t operation) {
    if (operation != 1 || !callbacks_.write) return;
    static_cast<void>(callbacks_.write(
        {0x53, 0x43},
        [this](bool success) {
            if (success) harness_.writeCompletions.fetch_add(1);
            harness_.notify();
        }
    ));
}

bool FakeSourceSession::send_video(
    std::span<const std::uint8_t> annexB,
    std::uint64_t sourceFrameId,
    std::uint32_t,
    bool keyframe
) {
    if (!can_accept_video() || !callbacks_.write) return false;
    mediaWritePending_.store(true);
    {
        std::scoped_lock lock(harness_.mutex);
        harness_.videoFrameIds.push_back(sourceFrameId);
        harness_.videoNalTypes.push_back(
            annexB.size() >= 5 ? annexB[4] : 0);
        harness_.videoKeyframes.push_back(keyframe ? 1U : 0U);
    }
    harness_.videoSends.fetch_add(1);
    const bool accepted = callbacks_.write(
        {0x56, 0x49},
        [this](bool success) {
            mediaWritePending_.store(false);
            if (success) {
                harness_.mediaWriteCompletions.fetch_add(1);
                if (callbacks_.onStreaming) callbacks_.onStreaming();
            }
            harness_.notify();
        }
    );
    if (!accepted) mediaWritePending_.store(false);
    harness_.notify();
    return accepted;
}

template <typename Predicate>
bool wait_for(
    Harness& harness,
    Predicate predicate,
    std::chrono::milliseconds timeout = 2s
) {
    std::unique_lock lock(harness.mutex);
    return harness.changed.wait_for(lock, timeout, std::move(predicate));
}

WindowsSourceRuntimeConfig make_config(Harness& harness) {
    WindowsSourceRuntimeConfig config;
    config.localPeerId = "windows-source-runtime-test";
    config.deviceName = "test-source";
    config.videoConfig.width = 640;
    config.videoConfig.height = 480;
    config.videoConfig.refreshRate = 60;
    config.videoConfig.streamEpoch = 1;
    config.firstLifecycleGeneration = 100;
    config.firstRecoveryRequestId = 200;
    config.callbacks.onIdle = [&harness] {
        harness.idleNotifications.fetch_add(1);
        harness.idle.store(true);
        harness.notify();
    };
    config.callbacks.onState = [&harness](superconnect::WindowsSourceRuntimeState state) {
        if (state == superconnect::WindowsSourceRuntimeState::streaming) {
            harness.streaming.store(true);
        }
        harness.notify();
    };
    config.callbacks.onLog = [&harness](std::string) { harness.notify(); };
    config.effects.startTransport = [&harness](
        const WindowsSourceEndpoint& endpoint,
        WindowsSourceTransportIdentity identity,
        WindowsSourceTransportCallbacks callbacks
    ) {
        if (endpoint.port != harness.expectedEndpointPort.load()
            || endpoint.host != "127.0.0.1") return false;
        harness.lastEndpointPort.store(endpoint.port);
        {
            std::scoped_lock lock(harness.mutex);
            harness.transportIdentity = identity;
            harness.onConnected = std::move(callbacks.onConnected);
            harness.onWriteCompleted = std::move(callbacks.onWriteCompleted);
            harness.onClosed = std::move(callbacks.onClosed);
        }
        harness.transportStarts.fetch_add(1);
        harness.notify();
        return true;
    };
    config.effects.writeTransport = [&harness](
        WindowsSourceTransportIdentity identity,
        std::uint64_t operation,
        std::vector<std::uint8_t> bytes
    ) {
        if (bytes.empty()) return false;
        {
            std::scoped_lock lock(harness.mutex);
            if (identity != harness.transportIdentity) return false;
            harness.pendingWrites.push_back(operation);
            harness.pendingWriteCount.fetch_add(1);
        }
        harness.notify();
        return true;
    };
    config.effects.stopTransport = [&harness] {
        harness.transportStops.fetch_add(1);
        harness.notify();
    };
    config.effects.startEncoder = [&harness](
        const superconnect::MfH264SourceEncoderConfig&,
        std::uint64_t generation,
        superconnect::MfH264SourceEncoder::OutputCallback callback,
        superconnect::MfH264SourceEncoder::TerminalCallback terminal
    ) {
        {
            std::scoped_lock lock(harness.mutex);
            harness.encoderGeneration = generation;
            harness.encoder = std::move(callback);
            harness.encoderTerminal = std::move(terminal);
        }
        harness.encoderStarts.fetch_add(1);
        harness.notify();
        return true;
    };
    config.effects.submitEncoderFrame = [&harness](
        ID3D11Texture2D*,
        std::uint64_t sourceFrameId,
        std::int64_t timestamp100ns,
        DXGI_MODE_ROTATION
    ) {
        FakeSourceSession* session = nullptr;
        std::function<void(MfH264EncodedFrame)> output;
        std::uint64_t generation = 0;
        {
            std::scoped_lock lock(harness.mutex);
            session = harness.session;
            output = harness.encoder;
            generation = harness.encoderGeneration;
        }
        if (session == nullptr || !session->records_active()) {
            harness.prematureSubmit.store(true);
            harness.notify();
            return false;
        }
        const bool keyframe = sourceFrameId == 7;
        {
            std::scoped_lock lock(harness.mutex);
            harness.encoderFrameIds.push_back(sourceFrameId);
            harness.encoderNalTypes.push_back(keyframe ? 0x65U : 0x41U);
        }
        harness.encoderSubmissions.fetch_add(1);
        if (output) {
            {
                std::scoped_lock lock(harness.mutex);
                harness.encodedFrameIds.push_back(sourceFrameId);
                harness.encodedNalTypes.push_back(keyframe ? 0x65U : 0x41U);
            }
            output(MfH264EncodedFrame{
                generation,
                sourceFrameId,
                timestamp100ns,
                keyframe,
                {0, 0, 0, 1, static_cast<std::uint8_t>(keyframe ? 0x65U : 0x41U)},
            });
        }
        harness.notify();
        return true;
    };
    config.effects.requestKeyframe = [&harness] {
        harness.keyframeRequests.fetch_add(1);
        harness.notify();
        return true;
    };
    config.effects.stopEncoder = [&harness] {
        harness.encoderStops.fetch_add(1);
        harness.notify();
    };
    config.effects.startCapture = [&harness](
        HMONITOR,
        std::uint64_t generation,
        WindowsSourceCapture::FrameCallback callback,
        WindowsSourceCapture::TerminalCallback terminal
    ) {
        APTTYPE apartmentType = APTTYPE_CURRENT;
        APTTYPEQUALIFIER qualifier = APTTYPEQUALIFIER_NONE;
        const bool isMta = SUCCEEDED(CoGetApartmentType(&apartmentType, &qualifier))
            && apartmentType == APTTYPE_MTA;
        {
            std::scoped_lock lock(harness.mutex);
            harness.capture = [&harness, callback = std::move(callback)](
                                  WindowsSourceFrame frame
                              ) mutable {
                harness.captureCallbacks.fetch_add(1);
                callback(std::move(frame));
            };
            harness.captureTerminal = std::move(terminal);
            static_cast<void>(generation);
        }
        harness.captureOnMta.store(isMta);
        harness.captureStarts.fetch_add(1);
        harness.notify();
        return true;
    };
    config.effects.stopCapture = [&harness] {
        harness.captureStops.fetch_add(1);
        harness.notify();
    };
    config.effects.makeSession = [&harness](
        std::string,
        std::string,
        superconnect::SourceVideoConfig,
        std::shared_ptr<superconnect::SourceAuthenticator>,
        SourceSessionCallbacks callbacks,
        std::uint64_t generation
    ) -> std::unique_ptr<WindowsSourceSessionPort> {
        return std::make_unique<FakeSourceSession>(harness, std::move(callbacks), generation);
    };
    return config;
}

WindowsSourceShareIntent test_intent() {
    return {
        {"127.0.0.1", 8888},
        {reinterpret_cast<HMONITOR>(static_cast<ULONG_PTR>(1)), 640, 480,
         DXGI_MODE_ROTATION_IDENTITY},
    };
}

void require(bool condition, std::string_view message) {
    if (!condition) throw std::runtime_error(std::string(message));
}

WindowsSourceTransportIdentity request_fake_source_ready(
    WindowsSourceRuntime& runtime, Harness& harness, int round = 1
) {
    require(runtime.share(test_intent(), true), "fake Source generation is queued");
    require(wait_for(harness, [&] { return harness.transportStarts.load() == round; }),
            "fake Source generation reaches transport");

    std::function<void(WindowsSourceTransportIdentity)> connected;
    WindowsSourceTransportIdentity identity{};
    {
        std::scoped_lock lock(harness.mutex);
        connected = harness.onConnected;
        identity = harness.transportIdentity;
    }
    require(connected != nullptr, "fake Source transport completion is installed");
    connected(identity);
    require(wait_for(harness, [&] { return harness.pendingWriteCount.load() == 1; }),
            "fake Source control record reaches the writer");
    harness.complete_write();
    require(wait_for(harness, [&] { return harness.writeCompletions.load() == round; }),
            "fake Source control record completes");

    FakeSourceSession* session = nullptr;
    {
        std::scoped_lock lock(harness.mutex);
        session = harness.session;
    }
    require(session != nullptr, "fake active Source session exists");
    session->set_records_active(true);
    session->signal_keyframe();
    session->signal_ready();
    return identity;
}

void start_fake_source_streaming(WindowsSourceRuntime& runtime, Harness& harness) {
    const auto identity = request_fake_source_ready(runtime, harness);
    require(wait_for(harness, [&] {
        return harness.encoderStarts.load() == 1 && harness.captureStarts.load() == 1;
    }), "fake Source Ready starts capture and encode effects");
    require(harness.keyframeRequests.load() == 0, "startup IDR satisfies the early request");

    std::function<void(WindowsSourceFrame)> capture;
    {
        std::scoped_lock lock(harness.mutex);
        capture = harness.capture;
    }
    require(capture != nullptr, "fake Source capture callback is installed");
    capture(WindowsSourceFrame{
        identity.generation, 1, 640, 480, DXGI_MODE_ROTATION_IDENTITY, 1'000'000, {}, 0,
    });
    require(wait_for(harness, [&] {
        return harness.videoSends.load() == 1 && harness.pendingWriteCount.load() == 1;
    }), "fake Source sends a captured and encoded frame");
    harness.complete_write();
    require(wait_for(harness, [&] {
        return harness.mediaWriteCompletions.load() == 1
            && runtime.snapshot().state == superconnect::WindowsSourceRuntimeState::streaming;
    }), "fake Source reaches active streaming after writer completion");
}

void exercise_controller_barrier(WindowsSourceRuntime& runtime, Harness& harness) {
    HWND parent = CreateWindowExW(
        0, L"STATIC", L"Superconnect Source Test", WS_POPUP,
        0, 0, 16, 16, nullptr, nullptr, GetModuleHandleW(nullptr), nullptr);
    if (parent == nullptr) {
        std::cout << "control fixture NOT_EXECUTED: no Win32 desktop parent\n";
        return;
    }
    ShowWindow(parent, SW_SHOWNOACTIVATE);
    superconnect::WindowsSourceController controller(runtime);
    require(controller.create_controls(parent), "Win32 Source child controls create");
    require(GetDlgItem(parent, superconnect::WindowsSourceView::endpointControl) != nullptr,
            "bounded endpoint EDIT exists");
    require(GetDlgItem(parent, superconnect::WindowsSourceView::monitorControl) != nullptr,
            "monitor COMBOBOX exists");
    require(GetDlgItem(parent, superconnect::WindowsSourceView::shareControl) != nullptr,
            "Share BUTTON exists");
    require(GetDlgItem(parent, superconnect::WindowsSourceView::stopControl) != nullptr,
            "Stop BUTTON exists");
    const bool parentVisible = IsWindowVisible(parent) != FALSE;
    require(IsWindowEnabled(GetDlgItem(parent, superconnect::WindowsSourceView::shareControl)),
            "Source controls are available on first launch");
    require(!IsWindowEnabled(GetDlgItem(parent, superconnect::WindowsSourceView::stopControl)),
            "Stop is disabled before sharing");
    require(!controller.blocks_receiver_start(), "idle Source allows receiving");
    SetWindowPos(parent, nullptr, 0, 0, 320, 640, SWP_NOMOVE | SWP_NOZORDER);
    controller.layout_controls();
    RECT field{};
    GetWindowRect(GetDlgItem(parent, superconnect::WindowsSourceView::endpointControl), &field);
    MapWindowPoints(nullptr, parent, reinterpret_cast<POINT*>(&field), 2);
    require(field.right <= 320, "portrait receiver must not clip the Source address field");
    if (parentVisible) {
        require(IsWindowVisible(
                    GetDlgItem(parent, superconnect::WindowsSourceView::endpointControl)),
                "Source controls are visible by default");
    }
    controller.set_receiver_fullscreen(true);
    if (parentVisible) {
        require(!IsWindowVisible(
                    GetDlgItem(parent, superconnect::WindowsSourceView::endpointControl)),
                "Source controls hide during Receiver fullscreen");
    }
    controller.set_receiver_fullscreen(false);
    if (parentVisible) {
        require(IsWindowVisible(
                    GetDlgItem(parent, superconnect::WindowsSourceView::endpointControl)),
                "Source controls restore after Receiver fullscreen");
    } else {
        std::cout << "fullscreen visibility NOT_EXECUTED: parent is headless\n";
    }
    const auto monitors = superconnect::WindowsSourceView::enumerate_monitors();
    if (!monitors.empty()) {
        start_fake_source_streaming(runtime, harness);
        controller.update_controls();
        const auto activeBeforeInvalidShare = runtime.snapshot();
        const auto stopsBeforeInvalidShare = harness.transportStops.load();
        require(activeBeforeInvalidShare.state
                    == superconnect::WindowsSourceRuntimeState::streaming
                    && activeBeforeInvalidShare.generation != 0
                    && activeBeforeInvalidShare.transportRunning
                    && activeBeforeInvalidShare.encoderRunning
                    && activeBeforeInvalidShare.captureRunning,
                "invalid endpoint probe starts from an active fake Source generation");

        SetWindowTextW(
            GetDlgItem(parent, superconnect::WindowsSourceView::endpointControl),
            L"127.0.0.1:0");
        SendMessageW(
            GetDlgItem(parent, superconnect::WindowsSourceView::monitorControl),
            CB_SETCURSEL, 0, 0);
        require(
            controller.handle_command(MAKEWPARAM(
                superconnect::WindowsSourceView::shareControl, BN_CLICKED)),
            "invalid endpoint Share command is handled");
        const auto activeAfterInvalidShare = runtime.snapshot();
        require(!controller.needs_receiver_stopped()
                    && controller.source_active()
                    && controller.blocks_receiver_start()
                    && activeAfterInvalidShare.generation
                        == activeBeforeInvalidShare.generation
                    && activeAfterInvalidShare.state
                        == superconnect::WindowsSourceRuntimeState::streaming
                    && activeAfterInvalidShare.transportRunning
                    && activeAfterInvalidShare.encoderRunning
                    && activeAfterInvalidShare.captureRunning
                    && harness.transportStarts.load() == 1
                    && harness.transportStops.load() == stopsBeforeInvalidShare,
                "invalid port does not stop or replace the active Source generation");

        harness.idle.store(false);
        require(controller.handle_command(MAKEWPARAM(
                    superconnect::WindowsSourceView::stopControl, BN_CLICKED)),
                "active Source Stop command is handled");
        require(wait_for(harness, [&] {
            return harness.idle.load()
                && runtime.snapshot().state == superconnect::WindowsSourceRuntimeState::idle;
        }), "active fake Source stops cleanly before explicit-port Share");
        require(harness.transportStops.load() == stopsBeforeInvalidShare + 1,
                "only the explicit Stop ends the active Source transport");

        harness.expectedEndpointPort.store(8891);
        SetWindowTextW(
            GetDlgItem(parent, superconnect::WindowsSourceView::endpointControl),
            L"127.0.0.1:8891");
        SendMessageW(
            GetDlgItem(parent, superconnect::WindowsSourceView::monitorControl),
            CB_SETCURSEL, 0, 0);
        const auto startsBeforeExplicitShare = harness.transportStarts.load();
        require(
            controller.handle_command(MAKEWPARAM(
                superconnect::WindowsSourceView::shareControl, BN_CLICKED)),
            "Share command is handled");
        require(controller.needs_receiver_stopped(), "Share waits for Receiver teardown");
        require(controller.blocks_receiver_start(), "pending Source intent blocks Receiver start");
        require(harness.transportStarts.load() == startsBeforeExplicitShare,
                "Share does not start the next runtime before Receiver teardown");
        controller.receiver_stopped();
        require(controller.blocks_receiver_start(),
                "receiver start stays blocked while Source start is queued");
        require(wait_for(harness, [&] { return harness.transportStarts.load() == 2; }),
                "receiver_stopped releases exactly one explicit-port Source intent");
        require(harness.lastEndpointPort.load() == 8891,
                "explicit endpoint port reaches the Source transport unchanged");
        harness.idle.store(false);
        require(controller.handle_command(MAKEWPARAM(
                    superconnect::WindowsSourceView::stopControl, BN_CLICKED)),
                "Stop command is handled");
        require(wait_for(harness, [&] {
            return harness.idle.load()
                && runtime.snapshot().state == superconnect::WindowsSourceRuntimeState::idle;
        }), "queued Source stop returns to idle");
        controller.update_controls();
        require(!controller.blocks_receiver_start() && !controller.source_active(),
                "idle Source runtime releases Receiver start barrier");
        controller.destroy_controls();
        DestroyWindow(parent);
        return;
    }
    controller.destroy_controls();
    DestroyWindow(parent);
    std::cout << "monitor selection NOT_EXECUTED: no interactive display\n";
}

void run_runtime_gate(bool recordsActive) {
    Harness harness;
    WindowsSourceRuntime runtime(make_config(harness));
    require(runtime.share(test_intent(), true), "runtime accepts receiver-stopped Source intent");
    require(!runtime.share(test_intent(), true), "duplicate Share cannot replace an in-flight start");
    require(wait_for(harness, [&] { return harness.transportStarts.load() == 1; }),
            "recovery dial reaches injected transport");

    std::function<void(WindowsSourceTransportIdentity)> connected;
    WindowsSourceTransportIdentity identity{};
    {
        std::scoped_lock lock(harness.mutex);
        connected = harness.onConnected;
        identity = harness.transportIdentity;
    }
    require(connected != nullptr, "transport completion callback is installed");
    connected(identity);
    require(wait_for(harness, [&] {
        return harness.pendingWriteCount.load() != 0;
    }),
            "canonical session writes through transport effect");
    harness.complete_write();
    require(wait_for(harness, [&] { return harness.writeCompletions.load() == 1; }),
            "writer completion, not queue acceptance, reaches session");

    FakeSourceSession* session = nullptr;
    {
        std::scoped_lock lock(harness.mutex);
        session = harness.session;
    }
    require(session != nullptr, "fake canonical Source session exists");
    session->signal_ready();
    require(wait_for(harness, [&] {
        return harness.encoderStarts.load() == 1 && harness.captureStarts.load() == 1;
    }), "native capture and encoder start only after Core Ready");
    require(harness.captureOnMta.load(), "capture effect runs on the runtime MTA worker");
    session->set_records_active(recordsActive);

    std::function<void(WindowsSourceFrame)> capture;
    {
        std::scoped_lock lock(harness.mutex);
        capture = harness.capture;
    }
    require(capture != nullptr, "capture callback is installed");
    capture(WindowsSourceFrame{
        identity.generation,
        7,
        640,
        480,
        DXGI_MODE_ROTATION_IDENTITY,
        1'000'000,
        {},
        0,
    });
    if (!recordsActive) {
        require(!wait_for(harness, [&] { return harness.prematureSubmit.load(); }),
                "pre-Record capture does not enter the encoder");
        static_cast<void>(runtime.stop());
        require(wait_for(harness, [&] { return harness.idle.load(); }),
                "user stop drains Source runtime");
        require(harness.encoderSubmissions.load() == 0 && harness.videoSends.load() == 0,
                "pre-Ready media is not sent");
        return;
    }
    require(wait_for(harness, [&] {
        return harness.videoSends.load() == 1 && harness.pendingWriteCount.load() == 1;
    }), "first Ready SC-RECORD frame is held for writer completion");
    require(harness.encoderSubmissions.load() == 1, "one capture is submitted to encoder");

    capture(WindowsSourceFrame{
        identity.generation,
        8,
        640,
        480,
        DXGI_MODE_ROTATION_IDENTITY,
        1'333'333,
        {},
        0,
    });
    capture(WindowsSourceFrame{
        identity.generation,
        9,
        640,
        480,
        DXGI_MODE_ROTATION_IDENTITY,
        1'666'666,
        {},
        0,
    });
    require(wait_for(harness, [&] { return harness.captureCallbacks.load() == 3; }),
            "later raw frames reach the runtime while the media write is pending");
    require(!wait_for(harness, [&] {
                return harness.encoderSubmissions.load() != 1 || harness.videoSends.load() != 1;
            }, 200ms),
            "pending media write blocks later raw frames from entering the encoder");
    require(runtime.snapshot().state != superconnect::WindowsSourceRuntimeState::terminal,
            "pending media write does not terminate the Source runtime");

    harness.complete_write();
    require(wait_for(harness, [&] {
        return harness.mediaWriteCompletions.load() == 1
            && harness.encoderSubmissions.load() == 2
            && harness.videoSends.load() == 2
            && harness.pendingWriteCount.load() == 1;
    }), "physical media completion releases exactly the latest raw frame");
    {
        std::scoped_lock lock(harness.mutex);
        require(harness.encoderFrameIds == std::vector<std::uint64_t>{7, 9},
                "only the first and latest raw frame enter the encoder");
        require(harness.encoderNalTypes == std::vector<std::uint8_t>{0x65, 0x41},
                "encoder receives an IDR followed by a non-IDR frame");
        require(harness.encodedFrameIds == std::vector<std::uint64_t>{7, 9},
                "the first and latest raw frame both produce encoded output");
        require(harness.encodedNalTypes == std::vector<std::uint8_t>{0x65, 0x41},
                "encoded output preserves the IDR-to-P dependency chain");
        require(harness.videoFrameIds == std::vector<std::uint64_t>{7, 9},
                "transport sends the first frame followed by the coalesced latest frame");
        require(harness.videoNalTypes == std::vector<std::uint8_t>{0x65, 0x41}
                    && harness.videoKeyframes == std::vector<std::uint8_t>{1, 0},
                "transport preserves IDR and non-IDR metadata");
    }
    harness.complete_write();
    require(wait_for(harness, [&] { return harness.mediaWriteCompletions.load() == 2; }),
            "next media write also completes");

    std::function<void(MfH264EncodedFrame)> encoded;
    {
        std::scoped_lock lock(harness.mutex);
        encoded = harness.encoder;
    }
    require(encoded != nullptr, "encoded callback remains available for ordering check");
    encoded(MfH264EncodedFrame{
        identity.generation,
        10,
        1'999'999,
        true,
        {0, 0, 0, 1, 0x65},
    });
    require(wait_for(harness, [&] { return harness.transportStops.load() == 1; }),
            "unsolicited encoder output starts worker-owned terminal stop");
    require(wait_for(harness, [&] {
        return runtime.snapshot().state == superconnect::WindowsSourceRuntimeState::terminal;
    }), "unsolicited encoder output reaches terminal state");
}

void run_transport_backlog_tests() {
    superconnect::WindowsSourcePacing pacing;
    pacing.reset(60);
    ScReceiverProgressWireV1 feedback{};
    feedback.session_generation = 7;
    feedback.decoder_generation = 1;
    auto report = [&](std::uint32_t received) {
        // Captured frame IDs are sparse. Only actual encoded sends count.
        for (auto& n : feedback.stage_counts) n = received;
        for (auto& id : feedback.latest_source_frame_ids) id = 100 * received;
        pacing.observe(feedback);
    };
    for (unsigned i = 1; i <= 4; ++i) pacing.queued(100 * i);
    report(2);
    report(3);
    require(pacing.rate() == 60, "coalesced capture IDs do not imply a network queue");
    for (unsigned i = 5; i <= 30; ++i) pacing.queued(100 * i);
    report(8);
    require(pacing.rate() < 60, "a healthy decoder does not conceal a growing TCP backlog");
    const auto reduced = pacing.rate();
    for (unsigned i = 0; i < 8; ++i) report(8);
    require(pacing.rate() == reduced, "replayed feedback never reapplies backoff");
    for (unsigned i = 31; i <= 300; ++i) pacing.queued(100 * i);
    report(11);
    require(pacing.rate() < reduced, "history is bounded when the receiver falls far behind");
    const auto slow = pacing.rate();
    report(300);
    for (unsigned i = 301; i <= 316; ++i) {
        pacing.queued(100 * i);
        report(i);
    }
    require(pacing.rate() > slow, "a caught-up receiver can regain throughput");
    pacing.reset(60);
    feedback.session_generation = 8;
    report(1);
    report(4);
    require(pacing.rate() == 60, "no send history from an earlier connection survives");
}

void run_pacing_tests() {
    using Pacing = superconnect::WindowsSourcePacing;
    Pacing pacing;
    const auto now = Pacing::Time{} + 10s;
    pacing.reset(30);
    require(pacing.next() <= now, "first frame is immediate");
    pacing.admitted(now);
    require(pacing.next() > now + 33ms && pacing.next() < now + 34ms,
            "respect negotiated frame interval");
    pacing.admitted(now + 1s);
    require(pacing.next() > now + 1s, "no catch-up burst after a quiet desktop");

    Pacing jitter;
    jitter.reset(60);
    jitter.admitted(now);
    const auto period = jitter.next() - now;
    for (int i = 1; i <= 120; ++i) {
        const auto deadline = jitter.next();
        require(deadline == now + i * period, "small wake delays must not compound");
        const auto wake = deadline + (i % 2 == 0 ? 2ms : 1ms);
        jitter.admitted(wake);
        require(jitter.next() >= wake + period - 2ms,
                "timer correction cannot create a catch-up burst");
    }
    const auto late = jitter.next() + 12ms;
    jitter.admitted(late);
    require(jitter.next() == late + period - 2ms, "long wake correction stays bounded");
    const auto paused = jitter.next() + 10s;
    jitter.admitted(paused);
    require(jitter.next() == paused + period, "a quiet desktop earns no credit");
    jitter.reset(120);
    jitter.admitted(now);
    const auto fastPeriod = jitter.next() - now;
    const auto fastWake = jitter.next() + 2ms;
    jitter.admitted(fastWake);
    require(jitter.next() >= fastWake + fastPeriod - fastPeriod / 8,
            "a faster source gets proportionately less correction");

    ScReceiverProgressWireV1 progress{};
    progress.session_generation = 1;
    progress.decoder_generation = 1;
    Pacing::Feedback feedback;
    auto advance = [&](unsigned received, unsigned submitted, unsigned rendered) {
        progress.stage_counts[0] += received;
        progress.stage_counts[1] += submitted;
        progress.stage_counts[2] += rendered;
        progress.stage_counts[3] += rendered;
        feedback = pacing.observe(progress);
    };
    advance(30, 30, 30);
    require(feedback.decision == Pacing::Decision::baseline && feedback.previousRate == 30
                && feedback.currentRate == 30 && feedback.pressure == 0,
            "baseline observation does not imply a rate change");
    advance(30, 11, 11);
    require(feedback.decision == Pacing::Decision::pressure && feedback.previousRate == 30
                && feedback.currentRate == 22 && feedback.received == 30
                && feedback.submitted == 11 && feedback.rendered == 11
                && feedback.pressure == Pacing::receiveSubmitGap,
            "diagnostic identifies actual admission backoff and decoder submission deficit");
    const auto backedOff = pacing.rate();
    require(backedOff < 30 && backedOff >= 10, "decoder backlog slows the raw source");
    for (int i = 0; i < 10; ++i) feedback = pacing.observe(progress);
    require(pacing.rate() == backedOff && feedback.decision == Pacing::Decision::ignored
                && feedback.previousRate == backedOff && feedback.currentRate == backedOff,
            "duplicate progress does not report a new pressure decision");
    auto stale = progress;
    stale.session_generation = 2;
    stale.stage_counts[0] += 40;
    pacing.observe(stale);
    require(pacing.rate() == backedOff, "another session cannot reduce the rate");
    for (int i = 0; i < 4; ++i) advance(20, 20, 20);
    require(pacing.rate() > backedOff && feedback.decision == Pacing::Decision::healthy
                && feedback.previousRate == backedOff && feedback.currentRate == backedOff + 2
                && feedback.pressure == 0,
            "healthy observation records recovery despite past drops");
    for (int i = 0; i < 60; ++i) advance(20, 20, 20);
    require(pacing.rate() == 30, "never exceed the source rate");
    for (int i = 0; i < 16; ++i) advance(30, 20, 10);
    require(pacing.rate() == 10, "backoff remains bounded");
    // Linux publishes every 100 ms, so a healthy 10 fps stream often
    // advances by only one frame per report.
    for (int i = 0; i < 12; ++i) advance(1, 1, 1);
    require(pacing.rate() > 10, "single-frame progress can recover from the minimum rate");
    const auto resumed = pacing.rate();
    for (int i = 0; i < 6; ++i) advance(2, 2, 2);
    require(pacing.rate() > resumed, "small feedback batches continue recovering");
    for (int i = 0; i < 18; ++i) advance(1, 0, 0);
    require(pacing.rate() == 10, "small unsubmitted batches still signal pressure");
    pacing.reset(30);
    advance(1, 1, 1);
    advance(2, 0, 0);
    advance(0, 2, 2);
    advance(1, 1, 1);
    require(pacing.rate() == 30, "late submissions count towards the open feedback batch");
    pacing.reset(5);
    advance(10, 2, 1);
    advance(10, 2, 1);
    require(pacing.rate() == 5 && pacing.next() <= now, "new generation restores its own rate");

    Harness harness;
    auto config = make_config(harness);
    config.videoConfig.refreshRate = 2;
    WindowsSourceRuntime runtime(std::move(config));
    start_fake_source_streaming(runtime, harness);
    const auto generation = runtime.snapshot().generation;
    for (std::uint64_t id : {2, 3, 4}) {
        harness.capture(WindowsSourceFrame{generation,id,640,480,DXGI_MODE_ROTATION_IDENTITY,
            static_cast<std::int64_t>(id * 1'000'000),{},0});
    }
    require(!wait_for(harness, [&] { return harness.videoSends.load() >= 2; }, 60ms),
            "rapid raw frames are not immediately encoded");
    require(wait_for(harness, [&] { return harness.videoSends.load() == 2; }),
            "the last pending frame is sent even if the desktop becomes quiet");
    {
        std::scoped_lock lock(harness.mutex);
        require(harness.videoFrameIds == std::vector<std::uint64_t>{1, 4},
                "only the latest raw frame reaches the encoder");
    }
    harness.complete_write();
    harness.capture(WindowsSourceFrame{generation,5,640,480,DXGI_MODE_ROTATION_IDENTITY,
        5'000'000,{},0});
    require(runtime.stop() && wait_for(harness,[&] { return harness.idle.load(); }),
            "stop drains the paced source");
    require(!wait_for(harness, [&] { return harness.videoSends.load() > 2; }, 540ms),
            "a retired pacing timer cannot release another frame");
}

void run_pacing_observer_tests() {
    Harness harness;
    auto config = make_config(harness);
    std::atomic<unsigned> observations{0};
    std::atomic<bool> valuesValid{true};
    config.callbacks.onPacingFeedback = [&](const superconnect::WindowsSourcePacing::Feedback& feedback) {
        const auto index = observations.fetch_add(1);
        using Pacing = superconnect::WindowsSourcePacing;
        if ((index == 0 && (feedback.decision != Pacing::Decision::baseline
                || feedback.previousRate != 60 || feedback.currentRate != 60))
            || (index == 1 && (feedback.decision != Pacing::Decision::pressure
                || feedback.previousRate != 60 || feedback.currentRate != 45
                || feedback.pressure != Pacing::receiveSubmitGap))
            || index > 1) valuesValid = false;
        throw std::runtime_error("diagnostic observer failure");
    };
    const auto capture = std::move(config.effects.startCapture);
    config.effects.startCapture = [&](HMONITOR monitor, std::uint64_t generation,
                                     WindowsSourceCapture::FrameCallback frame,
                                     WindowsSourceCapture::TerminalCallback terminal) {
        if (!capture(monitor, generation, std::move(frame), std::move(terminal))) return false;
        FakeSourceSession* session = nullptr;
        {
            std::scoped_lock lock(harness.mutex);
            session = harness.session;
        }
        // This effect runs on the source owner, matching real ingress callback ownership.
        ScReceiverProgressWireV1 progress{};
        progress.session_generation = 1;
        progress.decoder_generation = 1;
        for (auto& count : progress.stage_counts) count = 10;
        session->signal_progress(progress);
        progress.stage_counts[0] += 20;
        for (unsigned i = 1; i < 4; ++i) progress.stage_counts[i] += 10;
        session->signal_progress(progress);
        return true;
    };
    WindowsSourceRuntime runtime(std::move(config));
    start_fake_source_streaming(runtime, harness);
    require(observations == 2 && valuesValid,
            "runtime forwards real pacing decisions without observer exceptions interrupting media");
    require(runtime.stop() && wait_for(harness, [&] { return harness.idle.load(); }),
            "diagnostic observer cannot prevent normal stop and drain");
}

void run_deadline_tests() {
    using Timer = superconnect::WindowsSourceHandshakeDeadline;
    using Stage = superconnect::SourceHandshakeStage;
    const Timer::Clock::time_point start{};
    Timer timer(42, start);
    require(timer.deadline == start + 10s, "dial stays short");
    require(!timer.advance(42, Stage::authenticating, start)
            && !timer.advance(43, Stage::awaitingPeer, start), "reject skipped or stale transitions");
    require(timer.advance(42, Stage::awaitingPeer, start + 8s)
            && timer.deadline == start + 83s, "pairing budget starts at transport completion");
    require(!timer.advance(42, Stage::awaitingPeer, start + 44s)
            && timer.deadline == start + 83s, "duplicate approval wait cannot extend time");
    require(timer.advance(42, Stage::authenticating, start + 82s)
            && timer.deadline == start + 92s, "authentication has a fresh 10-second budget");
    require(!timer.advance(42, Stage::authenticating, start + 90s), "no authentication refresh");
    Timer expired(42, start);
    require(!expired.advance(42, Stage::awaitingPeer, start + 10s), "expired dial stays expired");
    Timer late(42, start);
    require(late.advance(42, Stage::awaitingPeer, start)
            && !late.advance(42, Stage::authenticating, start + 75s), "late consent rejected");
}

void run_recovery_window_tests() {
    Harness harness;
    auto config = make_config(harness);
    config.recoveryWindowMs = 1000;
    WindowsSourceRuntime runtime(std::move(config));
    require(runtime.share(test_intent(), true), "retry fixture starts");
    auto closeDial = [&](int count) {
        require(wait_for(harness, [&] { return harness.transportStarts.load() == count; }),
                "fallback and timed retry create fresh attempts");
        std::function<void(WindowsSourceTransportIdentity)> closed;
        WindowsSourceTransportIdentity identity;
        {
            std::scoped_lock lock(harness.mutex);
            closed = harness.onClosed;
            identity = harness.transportIdentity;
        }
        closed(identity);
    };
    closeDial(1);
    closeDial(2);
    require(wait_for(harness, [&] { return harness.transportStops.load() == 2; }),
            "both initial routes drained");
    require(!wait_for(harness, [&] { return harness.transportStarts.load() > 2; }, 75ms),
            "manual endpoint cannot bypass backoff");
    closeDial(3);
    closeDial(4);
    require(wait_for(harness, [&] { return harness.transportStarts.load() == 5; }),
            "second retry fires");
    require(wait_for(harness, [&] {
        return runtime.snapshot().state == superconnect::WindowsSourceRuntimeState::terminal;
    }), "overall recovery window survives retries and cancels an active attempt");
    require(harness.transportStops.load() == 5 && harness.encoderStarts.load() == 0,
            "expired attempt drained without starting media");
    require(runtime.stop() && wait_for(harness, [&] { return harness.idle.load(); }),
            "user can dismiss the failed attempt");
    require(runtime.share(test_intent(), true), "can start again after expiry");
    closeDial(6);
    closeDial(7);
    require(wait_for(harness, [&] { return harness.transportStops.load() == 7; }),
            "a fresh attempt can wait for retry");
    require(runtime.stop() && wait_for(harness, [&] { return harness.idleNotifications.load() == 2; }),
            "user stop cancels pending retry");
    require(!wait_for(harness, [&] { return harness.transportStarts.load() > 7; }, 350ms),
            "cancelled retry stays cancelled");
}

void run_media_failure_tests() {
    for (int fault : {0, 1, 2}) {
        Harness harness;
        WindowsSourceRuntime runtime(make_config(harness));
        start_fake_source_streaming(runtime, harness);
        const auto generation = runtime.snapshot().generation;
        harness.encoderTerminal(generation + 1);
        harness.session->signal_keyframe();
        require(wait_for(harness, [&] { return harness.keyframeRequests.load() == 1; }),
                "stale failure does not affect the active encoder");
        if (fault == 0) {
            harness.encoderTerminal(generation);
        } else {
            WindowsSourceFrame frame{
                generation, 2, 640, 480, DXGI_MODE_ROTATION_IDENTITY, 2'000'000, {}, 0,
            };
            if (fault == 1) frame.width = 800;
            if (fault == 2) frame.rotation = DXGI_MODE_ROTATION_ROTATE90;
            harness.capture(std::move(frame));
        }
        require(wait_for(harness, [&] {
            return runtime.snapshot().state == superconnect::WindowsSourceRuntimeState::terminal;
        }), "current encoder or display failure terminates the session");
        require(harness.encoderSubmissions.load() == 1 && harness.captureStops.load() == 1
                && harness.encoderStops.load() == 1 && harness.transportStops.load() == 1,
                "invalid media never sent and effects drained exactly once");
    }
}

enum class PauseAt { encoder, capture, submitted };

struct EffectPause {
    std::binary_semaphore entered{0};
    std::binary_semaphore resume{0};
    std::atomic_bool timedOut{false};

    void block() {
        entered.release();
        if (!resume.try_acquire_for(5s)) timedOut.store(true);
    }

    template <typename Callback>
    void after_first_success(Callback& effect) {
        effect = [this, original = effect, first = true](auto&&... args) mutable {
            const bool ok = original(std::forward<decltype(args)>(args)...);
            if (ok && std::exchange(first, false)) {
                block();
            }
            return ok;
        };
    }
};

bool run_stop_admission(PauseAt at, bool shutdown) {
    Harness harness;
    EffectPause pause;
    std::atomic_int ready{0};
    auto config = make_config(harness);
    config.callbacks.onState = [&](superconnect::WindowsSourceRuntimeState state) {
        if (state == superconnect::WindowsSourceRuntimeState::ready) ready.fetch_add(1);
        harness.notify();
    };
    if (at == PauseAt::encoder) pause.after_first_success(config.effects.startEncoder);
    if (at == PauseAt::capture) pause.after_first_success(config.effects.startCapture);
    if (at == PauseAt::submitted) pause.after_first_success(config.effects.submitEncoderFrame);

    WindowsSourceRuntime runtime(std::move(config));
    const auto identity = request_fake_source_ready(runtime, harness);
    const auto frame = [&](std::uint64_t id) {
        std::function<void(WindowsSourceFrame)> capture;
        {
            std::scoped_lock lock(harness.mutex);
            capture = harness.capture;
        }
        require(capture != nullptr, "stop fixture has the fake capture callback");
        capture(WindowsSourceFrame{
            identity.generation, id, 640, 480, DXGI_MODE_ROTATION_IDENTITY,
            static_cast<std::int64_t>(id) * 1'000'000, {}, 0,
        });
    };
    if (at == PauseAt::submitted) {
        require(wait_for(harness, [&] { return ready.load() == 1; }),
                "source becomes ready before a simulated encoder output");
        frame(7);
    }
    require(pause.entered.try_acquire_for(2s), "owner reached the controlled effect");
    // Capture callbacks may arrive while startCapture is still returning. A later
    // frame must not replace a frame on the other side of the user's Stop.
    if (at == PauseAt::capture) frame(7);
    if (shutdown) runtime.shutdown();
    else require(runtime.stop(), "stop was accepted while the owner was busy");
    if (at == PauseAt::capture) frame(8);
    pause.resume.release();
    require(wait_for(harness, [&] { return harness.idleNotifications.load() == 1; }),
            "source drained after cancellation");
    require(!pause.timedOut.load(), "Stop returns without waiting for the paused driver");

    const int expectedCapture = at == PauseAt::encoder ? 0 : 1;
    const int expectedReady = at == PauseAt::submitted ? 1 : 0;
    {
        std::scoped_lock lock(harness.mutex);
        std::cout << "stop-admission " << (shutdown ? "shutdown" : "stop")
                  << " paused=" << (at == PauseAt::encoder ? "encoder" :
                                      at == PauseAt::capture ? "capture" : "submitted")
                  << " capture=" << harness.captureStarts.load()
                  << " ready=" << ready.load()
                  << " submitted=" << harness.encoderSubmissions.load()
                  << " firstId=" << (harness.encoderFrameIds.empty() ? 0 : harness.encoderFrameIds.front())
                  << " videos=" << harness.videoSends.load()
                  << " writes=" << harness.pendingWriteCount.load()
                  << " encoderStops=" << harness.encoderStops.load() << std::endl;
    }
    const bool clean = runtime.snapshot().state == superconnect::WindowsSourceRuntimeState::idle
        && !runtime.snapshot().sourceStartQueued && ready.load() == expectedReady
        && harness.encoderStarts.load() == 1 && harness.encoderStops.load() == 1
        && harness.captureStarts.load() == expectedCapture && harness.captureStops.load() == expectedCapture
        && harness.transportStops.load() == 1 && harness.encoderSubmissions.load() == expectedReady
        && harness.videoSends.load() == 0 && harness.pendingWriteCount.load() == 0;
    if (shutdown) {
        require(!runtime.share(test_intent(), true), "shutdown does not admit new sharing");
    } else if (at == PauseAt::encoder) {
        const int priorReady = ready.load();
        const auto fresh = request_fake_source_ready(runtime, harness, 2);
        require(fresh.generation != identity.generation, "new Share gets a fresh generation");
        require(wait_for(harness, [&] { return ready.load() == priorReady + 1; }),
                "previous stop does not block a new generation");
        require(runtime.stop() && wait_for(harness, [&] { return harness.idleNotifications.load() == 2; }),
                "fresh generation stops cleanly");
    }
    return clean;
}

void run_cancel_queued_share(bool shutdown) {
    Harness harness;
    EffectPause idle;
    auto config = make_config(harness);
    config.callbacks.onIdle = [&, notify = config.callbacks.onIdle] {
        notify();
        if (harness.idleNotifications.load() == 1) idle.block();
    };
    WindowsSourceRuntime runtime(std::move(config));
    require(runtime.stop(), "Stop while idle is harmless");
    request_fake_source_ready(runtime, harness);
    require(wait_for(harness, [&] { return harness.captureStarts.load() == 1; }),
            "idle Stop cannot cancel a later Share");
    require(runtime.stop() && idle.entered.try_acquire_for(2s),
            "owner pauses after publishing Idle");
    require(runtime.share(test_intent(), true) && runtime.snapshot().sourceStartQueued,
            "fresh Share is queued while the old idle callback returns");
    if (shutdown) runtime.shutdown();
    else require(runtime.stop(), "Stop cancels a queued Share");
    require(!runtime.share(test_intent(), true), "cancellation rejects a concurrent Share");
    idle.resume.release();
    require(wait_for(harness, [&] { return harness.idleNotifications.load() == 2; }),
            "worker acknowledges cancellation of queued Share");
    const auto snapshot = runtime.snapshot();
    require(!idle.timedOut.load() && !snapshot.sourceStartQueued && snapshot.generation == 0
                && snapshot.state == superconnect::WindowsSourceRuntimeState::idle
                && harness.transportStarts.load() == 1 && harness.encoderStarts.load() == 1
                && harness.captureStarts.load() == 1,
            "cancelled queued Share cannot start transport, encoder or capture");
}

void run_full_queue_stop(bool cancelImmediately) {
    Harness harness;
    EffectPause startup;
    EffectPause drain;
    auto config = make_config(harness);
    startup.after_first_success(config.effects.startCapture);
    if (cancelImmediately) {
        config.effects.stopEncoder = [&, stop = config.effects.stopEncoder] {
            stop();
            drain.block();
        };
    }
    {
        WindowsSourceRuntime runtime(std::move(config));
        request_fake_source_ready(runtime, harness);
        require(startup.entered.try_acquire_for(2s), "owner pauses with a live Source");
        // Fill the bounded queue without overflow. A second Share is invalid
        // even if this queue is full and must not close the current session.
        {
            std::scoped_lock lock(harness.mutex);
            for (int i = 0; i < 128; ++i) harness.session->signal_keyframe();
        }
        require(!runtime.share(test_intent(), true), "duplicate Share rejected at capacity");
        if (cancelImmediately) {
            require(runtime.stop() && runtime.stop(), "Stop is coalesced outside the full queue");
        }
        startup.resume.release();
        if (!cancelImmediately) {
            require(wait_for(harness, [&] { return harness.keyframeRequests.load() == 128; }),
                    "rejected Share cannot turn a full queue into a terminal overflow");
            require(runtime.stop(), "stop after completing outstanding requests");
        } else {
            require(drain.entered.try_acquire_for(2s), "Stop drains despite a full queue");
            runtime.shutdown();
            require(!runtime.stop(), "ordinary Stop cannot downgrade Shutdown");
            drain.resume.release();
        }
        require(wait_for(harness, [&] { return harness.idleNotifications.load() == 1; }),
                "Stop finishes its owner drain");
        if (cancelImmediately) {
            require(!runtime.share(test_intent(), true) && !runtime.stop(),
                    "Shutdown during user drain permanently closes admission");
        }
    }
    require(!startup.timedOut.load() && !drain.timedOut.load()
                && harness.keyframeRequests.load() == (cancelImmediately ? 0 : 128)
                && harness.encoderStops.load() == 1 && harness.captureStops.load() == 1
                && harness.transportStops.load() == 1
                && (!cancelImmediately || harness.idleNotifications.load() == 1),
            "full-queue cancellation drains each successful start once");
}

void run_stop_admission_tests() {
    bool passed = run_stop_admission(PauseAt::encoder, false);
    passed = run_stop_admission(PauseAt::encoder, true) && passed;
    passed = run_stop_admission(PauseAt::capture, false) && passed;
    passed = run_stop_admission(PauseAt::submitted, false) && passed;
    require(passed, "cancelled Source admitted new capture, Ready, encode or video work");
    run_cancel_queued_share(false);
    run_cancel_queued_share(true);
    run_full_queue_stop(false);
    run_full_queue_stop(true);
    std::cout << "stop-admission queued-share=cancelled idle-restart=ok"
                 " full-queue=drained shutdown-during-stop=closed\n";
}

void run_rejected_share() {
    Harness harness;
    WindowsSourceRuntime runtime(make_config(harness));
    require(!runtime.share(test_intent(), false), "reject Share until receiver teardown completes");
    auto invalid = test_intent();
    invalid.monitor.monitor = nullptr;
    require(!runtime.share(invalid, true), "reject missing capture target");
    const auto snapshot = runtime.snapshot();
    require(!snapshot.sourceStartQueued
                && snapshot.state == superconnect::WindowsSourceRuntimeState::idle,
            "rejected requests preserve the idle receiver barrier");
    require(harness.transportStarts.load() == 0, "rejected Source request never starts transport");
}

void run_stale_session_callbacks() {
    Harness harness;
    WindowsSourceRuntime runtime(make_config(harness));
    require(runtime.share(test_intent(), true), "first Source generation is queued");
    require(wait_for(harness, [&] { return harness.transportStarts.load() == 1; }),
            "first Source generation reaches transport");

    std::function<void(WindowsSourceTransportIdentity)> connected;
    WindowsSourceTransportIdentity firstIdentity{};
    {
        std::scoped_lock lock(harness.mutex);
        connected = harness.onConnected;
        firstIdentity = harness.transportIdentity;
    }
    require(connected != nullptr, "first transport callback is installed");
    connected(firstIdentity);
    require(wait_for(harness, [&] { return harness.pendingWriteCount.load() != 0; }),
            "first session control write is pending");
    harness.complete_write();
    require(wait_for(harness, [&] { return harness.writeCompletions.load() == 1; }),
            "first session control write completes");

    harness.idle.store(false);
    static_cast<void>(runtime.stop());
    require(wait_for(harness, [&] { return harness.idle.load(); }),
            "first Source generation stops before recovery dial");
    std::vector<SourceSessionCallbacks> stale;
    {
        std::scoped_lock lock(harness.mutex);
        stale = harness.staleSessionCallbacks;
    }
    require(stale.size() == 1, "old session callbacks are retained for the fence fixture");

    harness.idle.store(false);
    require(runtime.share(test_intent(), true), "second Source generation is queued");
    require(wait_for(harness, [&] { return harness.transportStarts.load() == 2; }),
            "second Source generation reaches transport");
    WindowsSourceTransportIdentity secondIdentity{};
    FakeSourceSession* secondSession = nullptr;
    {
        std::scoped_lock lock(harness.mutex);
        secondIdentity = harness.transportIdentity;
        secondSession = harness.session;
    }
    require(firstIdentity.generation != secondIdentity.generation,
            "recovery creates a fresh Source generation");
    require(secondSession != nullptr, "second Source session exists");
    stale.front().onReady();
    stale.front().onStreaming();
    stale.front().onState(superconnect::SourceSessionState::authenticating);
    stale.front().onCloseTransport();
    stale.front().onRequestKeyframe(1);
    secondSession->signal_state(superconnect::SourceSessionState::authenticating);
    require(wait_for(harness, [&] {
        return runtime.snapshot().state
            == superconnect::WindowsSourceRuntimeState::authenticating;
    }), "current-generation state callback remains accepted after stale callbacks");
    require(harness.encoderStarts.load() == 0 && harness.captureStarts.load() == 0,
            "stale Ready callback does not start new-generation capture or encoder");
    require(harness.keyframeRequests.load() == 0,
            "stale keyframe callback does not request a new-generation keyframe");
    require(runtime.snapshot().state != superconnect::WindowsSourceRuntimeState::terminal,
            "stale session callbacks do not poison the new Source runtime");

    harness.idle.store(false);
    static_cast<void>(runtime.stop());
    require(wait_for(harness, [&] { return harness.idle.load(); }),
            "second Source generation stops cleanly after stale callback probe");
}

}  // namespace

int main(int argc, char** argv) {
    try {
        run_stop_admission_tests();
        if (argc == 2 && std::string_view(argv[1]) == "--stop-admission-only") return 0;
        Harness controlHarness;
        WindowsSourceRuntime controlRuntime(make_config(controlHarness));
        exercise_controller_barrier(controlRuntime, controlHarness);
        controlRuntime.shutdown();

        run_transport_backlog_tests();
        run_pacing_tests();
        run_pacing_observer_tests();
        run_deadline_tests();
        run_recovery_window_tests();
        run_media_failure_tests();
        run_rejected_share();
        run_stale_session_callbacks();
        run_runtime_gate(false);
        run_runtime_gate(true);
        std::cout << "ok: Windows Source runtime/control gate PASS\n";
        return 0;
    } catch (const std::exception& error) {
        std::cerr << "FAIL: " << error.what() << '\n';
        return 1;
    }
}

#else

int main() { return 0; }

#endif
