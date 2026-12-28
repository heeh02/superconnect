#include "windows_android_lab_support.hpp"
#include "windows_android_frame_age.hpp"
#include "windows_android_stream_counts.hpp"
#include "windows_android_wgc_capture.hpp"

#ifdef _WIN32

#include "core/rust_auth_v1.hpp"
#include "core/source_session.hpp"
#include "win/windows_source_runtime.hpp"
#include "win/cng_source_authenticator.hpp"
#include "win/windows_source_view.hpp"

#include <windows.h>
#include <bcrypt.h>
#include <d3d11.h>
#include <wrl/client.h>

#include <algorithm>
#include <array>
#include <atomic>
#include <chrono>
#include <condition_variable>
#include <cstdint>
#include <filesystem>
#include <functional>
#include <iostream>
#include <iterator>
#include <memory>
#include <mutex>
#include <optional>
#include <span>
#include <stdexcept>
#include <string>
#include <string_view>
#include <syncstream>
#include <thread>
#include <utility>
#include <vector>

namespace superconnect::windows_android_lab {
namespace {

using Microsoft::WRL::ComPtr;
using namespace std::chrono_literals;

constexpr std::string_view kLocalPeer = "mac-source";
constexpr std::string_view kRemotePeer = "android-lab-receiver";
constexpr std::uint32_t kWidth = 320;
constexpr std::uint32_t kHeight = 240;
constexpr std::uint32_t kFrameRate = 30;
constexpr std::uint64_t kFirstFrameId = 90'001;
constexpr std::uint64_t kLastFrameId = 90'010;
constexpr std::uint64_t kFrameCount = 10;
constexpr auto kRunTimeout = 120s;
constexpr std::size_t kWireStageCount = SC_RECEIVER_PROGRESS_TRANSITION_COUNT;
constexpr std::size_t kStateTraceCapacity = 16;
static_assert(kWireStageCount == 4);

enum class LabFailure : std::uint8_t {
    none,
    runtimeTerminal,
    unexpectedRecovering,
    progressHeaderMismatch,
    progressStageMismatch,
};

std::string_view runtime_state_name(WindowsSourceRuntimeState state) noexcept {
    switch (state) {
    case WindowsSourceRuntimeState::idle: return "idle";
    case WindowsSourceRuntimeState::selecting: return "selecting";
    case WindowsSourceRuntimeState::connecting: return "connecting";
    case WindowsSourceRuntimeState::authenticating: return "authenticating";
    case WindowsSourceRuntimeState::ready: return "ready";
    case WindowsSourceRuntimeState::streaming: return "streaming";
    case WindowsSourceRuntimeState::recovering: return "recovering";
    case WindowsSourceRuntimeState::stopping: return "stopping";
    case WindowsSourceRuntimeState::terminal: return "terminal";
    }
    return "unknown";
}

void require(bool condition, std::string_view message) {
    if (!condition) throw std::runtime_error(std::string(message));
}

void wipe(std::span<std::uint8_t> bytes) noexcept {
    if (!bytes.empty()) SecureZeroMemory(bytes.data(), bytes.size());
}

class LabObserver final {
public:
    using Deadline = std::chrono::steady_clock::time_point;

    explicit LabObserver(bool realWgc = false, bool trackAge = false) : realWgc_(realWgc) {
        if (trackAge) {
            counts = std::make_unique<WindowStreamCounts>();
            all_ = std::make_unique<WindowFrameAge>();
            interval_ = std::make_unique<WindowFrameAge>();
        }
    }

    static std::int64_t now_us() noexcept {
        return std::chrono::duration_cast<std::chrono::microseconds>(
            std::chrono::steady_clock::now().time_since_epoch()).count();
    }

    void remember(const WindowsSourceFrame& frame) {
        const auto delivered = now_us();
        std::scoped_lock lock(mutex_);
        all_->remember(frame.sourceFrameId, delivered);
        ++captured;
    }

    std::unique_ptr<WindowStreamCounts> counts;
    std::atomic<std::uint64_t> captured = 0, encoded = 0;
    void print_counts(std::ostream& stream) const {
        if (!counts) return;
        stream << " captured=" << captured.load() << " videoAccepted=" << encoded.load();
        counts->print(stream);
    }

    std::atomic<bool> hardware = false, fallback = false, drained = false;
    void encoder_path(const MfH264EncoderReport& report) {
        using Path = MfH264EncoderReport::Path;
        if (report.path == Path::hardware) hardware = true;
        if (report.path == Path::fallback) fallback = true;
        if (report.path == Path::drainComplete) drained = true;
        const auto tag = report.path == Path::hardware ? "hardware"
            : report.path == Path::fallback ? "fallback"
            : report.path == Path::software ? "software"
            : report.path == Path::drainComplete ? "drained" : "aborted";
        std::string name;
        for (const auto ch : report.name) name += ch >= 32 && ch <= 126 ? static_cast<char>(ch) : '?';
        std::osyncstream(std::cout) << "ENCODER path=" << tag << " stage=" << report.stage
            << " hr=0x" << std::hex << static_cast<DWORD>(report.status)
            << " adapter=0x" << report.adapter.LowPart << " name=" << name << std::endl;
    }

    void print_age(bool final) {
        auto sample = std::make_unique<WindowFrameAge>();
        {
            std::scoped_lock lock(mutex_);
            sample.swap(final ? all_ : interval_);
        }
        sample->print(std::cout);
    }

    void on_state(WindowsSourceRuntimeState state) {
        {
            std::scoped_lock lock(mutex_);
            state_ = state;
            if (stateTraceCount_ < stateTrace_.size()) {
                stateTrace_[stateTraceCount_++] = state;
            } else {
                stateTraceTruncated_ = true;
            }
            if (state == WindowsSourceRuntimeState::ready
                || state == WindowsSourceRuntimeState::streaming) {
                readySeen_ = true;
            }
            if (state == WindowsSourceRuntimeState::terminal && !expectedNormalStop_) {
                fail_locked(LabFailure::runtimeTerminal);
            } else if (readySeen_ && state == WindowsSourceRuntimeState::recovering
                       && !expectedNormalStop_) {
                fail_locked(LabFailure::unexpectedRecovering);
            }
        }
        changed_.notify_all();
    }

    void on_idle() {
        {
            std::scoped_lock lock(mutex_);
            idleSeen_ = true;
        }
        changed_.notify_all();
    }

    void on_log(std::string message) {
        std::scoped_lock lock(mutex_);
        lastLog_ = std::move(message);
    }

    void expect_progress(std::uint64_t count, std::uint32_t sourceFrameId) {
        std::scoped_lock lock(mutex_);
        expectedCount_ = count;
        expectedFrameId_ = sourceFrameId;
    }

    void on_progress(const ScReceiverProgressWireV1& value) noexcept {
        {
            std::scoped_lock lock(mutex_);
            if (value.struct_size != sizeof(value) || value.api_version != SC_API_VERSION_V1
                || value.awaiting_keyframe > 1
                || (latestProgress_ && latestProgress_->session_generation != value.session_generation)) {
                fail_locked(LabFailure::progressHeaderMismatch);
            } else {
                validate_progress_locked(value);
                if (all_ && value.latest_source_frame_ids[3] != 0) {
                    all_->feedback(value.latest_source_frame_ids[3], now_us(), interval_.get());
                }
                latestProgress_ = value;
            }
        }
        changed_.notify_all();
    }

    void wait_ready(Deadline deadline) {
        std::unique_lock lock(mutex_);
        const bool completed = changed_.wait_until(lock, deadline, [this] {
            return readySeen_ || failure_ != LabFailure::none;
        });
        finish_wait_locked(completed, "timed out waiting for Windows Source Ready");
    }

    void wait_progress(
        std::uint64_t expectedCount,
        std::uint32_t expectedFrameId,
        Deadline deadline
    ) {
        std::unique_lock lock(mutex_);
        const bool completed = changed_.wait_until(lock, deadline, [this, expectedCount,
                                                                    expectedFrameId] {
            return progress_matches_locked(expectedCount, expectedFrameId)
                || failure_ != LabFailure::none;
        });
        finish_wait_locked(completed, "timed out waiting for canonical receiver progress");
    }

    bool progress_at_least(std::uint64_t expectedCount) const {
        std::scoped_lock lock(mutex_);
        if (!latestProgress_) return false;
        for (std::size_t index = 0; index < kWireStageCount; ++index) {
            if (latestProgress_->stage_counts[index] < expectedCount) return false;
        }
        return true;
    }

    ScReceiverProgressWireV1 progress() const {
        std::scoped_lock lock(mutex_);
        return latestProgress_.value_or(ScReceiverProgressWireV1{});
    }

    void wait_idle(Deadline deadline) {
        std::unique_lock lock(mutex_);
        const bool completed = changed_.wait_until(lock, deadline, [this] {
            return idleSeen_ || failure_ != LabFailure::none;
        });
        finish_wait_locked(completed, "timed out waiting for Source idle/transport close");
    }

    void throw_if_failed() const {
        std::scoped_lock lock(mutex_);
        if (failure_ != LabFailure::none) {
            if (counts) {
                std::osyncstream stream(std::cout);
                stream << "STOP stats=1";
                print_counts(stream);
                stream << std::endl;
            }
            throw std::runtime_error(failure_message_locked());
        }
    }

    void expect_normal_stop() {
        std::scoped_lock lock(mutex_);
        expectedNormalStop_ = true;
    }

    void assert_final_progress() const {
        std::scoped_lock lock(mutex_);
        require(progress_matches_locked(kFrameCount, static_cast<std::uint32_t>(kLastFrameId)),
                "final receiver progress is not 4x10 at sourceFrameId 90010");
    }

private:
    void validate_progress_locked(const ScReceiverProgressWireV1& value) noexcept {
        for (std::size_t index = 0; index < kWireStageCount; ++index) {
            const auto count = value.stage_counts[index];
            const auto frameId = value.latest_source_frame_ids[index];
            bool mismatch = false;
            if (realWgc_) {
                mismatch = count < priorCounts_[index]
                    || frameId < priorFrameIds_[index]
                    || (count == 0 && frameId != 0)
                    || (count != 0 && frameId == 0)
                    || (count == priorCounts_[index] && frameId != priorFrameIds_[index])
                    || (count > priorCounts_[index] && frameId <= priorFrameIds_[index]);
            } else {
                mismatch = count < priorCounts_[index]
                    || frameId < priorFrameIds_[index]
                    || count > kFrameCount
                    || count > expectedCount_
                    || count > priorCounts_[index] + 1
                    || (count == priorCounts_[index] && frameId != priorFrameIds_[index])
                    || (count == 0 && frameId != 0)
                    || (count != 0 && (frameId < kFirstFrameId || frameId > kLastFrameId))
                    || frameId > expectedFrameId_;
            }
            if (mismatch) {
                fail_locked(LabFailure::progressStageMismatch);
                return;
            }
            priorCounts_[index] = count;
            priorFrameIds_[index] = frameId;
        }
    }

    bool progress_matches_locked(
        std::uint64_t expectedCount,
        std::uint32_t expectedFrameId
    ) const noexcept {
        if (!latestProgress_) return false;
        for (std::size_t index = 0; index < kWireStageCount; ++index) {
            if (latestProgress_->stage_counts[index] != expectedCount
                || latestProgress_->latest_source_frame_ids[index] != expectedFrameId) {
                return false;
            }
        }
        return true;
    }

    void fail_locked(LabFailure failure) noexcept {
        if (failure_ == LabFailure::none) failure_ = failure;
    }

    std::string failure_message_locked() const {
        std::string message;
        switch (failure_) {
        case LabFailure::runtimeTerminal:
            message = "Windows Source runtime reached terminal";
            break;
        case LabFailure::unexpectedRecovering:
            message = "Windows Source runtime recovered before expected normal stop";
            break;
        case LabFailure::progressHeaderMismatch:
            message = "canonical receiver_progress header mismatch";
            break;
        case LabFailure::progressStageMismatch:
            message = "canonical receiver_progress stage mismatch";
            break;
        case LabFailure::none:
            message = "unknown lab failure";
            break;
        }
        message += " [expected_normal_stop=";
        message += expectedNormalStop_ ? "true" : "false";
        message += " last_state=";
        message += runtime_state_name(state_);
        message += " state_trace=";
        for (std::size_t index = 0; index < stateTraceCount_; ++index) {
            if (index != 0) message += ">";
            message += runtime_state_name(stateTrace_[index]);
        }
        if (stateTraceTruncated_) message += ">...";
        message += "]";
        return lastLog_.empty() ? message : message + ": " + lastLog_;
    }

    void finish_wait_locked(bool completed, std::string_view timeout) const {
        if (failure_ != LabFailure::none) throw std::runtime_error(failure_message_locked());
        if (!completed) {
            throw std::runtime_error(lastLog_.empty()
                ? std::string(timeout) : std::string(timeout) + ": " + lastLog_);
        }
    }

    mutable std::mutex mutex_;
    std::condition_variable changed_;
    WindowsSourceRuntimeState state_ = WindowsSourceRuntimeState::idle;
    bool readySeen_ = false;
    bool idleSeen_ = false;
    bool expectedNormalStop_ = false;
    bool realWgc_ = false;
    std::unique_ptr<WindowFrameAge> all_, interval_;
    std::array<WindowsSourceRuntimeState, kStateTraceCapacity> stateTrace_{};
    std::size_t stateTraceCount_ = 0;
    bool stateTraceTruncated_ = false;
    std::uint64_t expectedCount_ = 0;
    std::uint32_t expectedFrameId_ = 0;
    std::array<std::uint64_t, kWireStageCount> priorCounts_{};
    std::array<std::uint32_t, kWireStageCount> priorFrameIds_{};
    std::optional<ScReceiverProgressWireV1> latestProgress_;
    std::string lastLog_;
    LabFailure failure_ = LabFailure::none;
};

class LabSourceAuthenticator final : public SourceAuthenticator {
public:
    LabSourceAuthenticator() {
        secret_.fill(0x5a);
        enrollmentPrivate_.fill(0x11);
    }

    ~LabSourceAuthenticator() override { reset(); }

    std::optional<std::array<std::uint8_t, 65>> local_enrollment_public_key() override {
        if (wiped_.load()) return std::nullopt;
        const auto result = RustAuthV1::public_key(enrollmentPrivate_);
        return result
            ? std::optional<std::array<std::uint8_t, 65>>(result.bytes)
            : std::nullopt;
    }

    CredentialState load_credential(std::string_view peerId) override {
        active_ = !wiped_.load() && peerId == kRemotePeer;
        return active_ ? CredentialState::present : CredentialState::unavailable;
    }

    bool open_enrollment(
        std::string_view,
        std::span<const std::uint8_t>,
        std::span<const std::uint8_t>,
        std::span<const std::uint8_t>,
        std::span<const std::uint8_t>
    ) override {
        return false;
    }

    std::optional<AuthProof> create_auth_proof(
        std::string_view peerId,
        std::span<const std::uint8_t> responderChallenge
    ) override {
        if (!active_ || peerId != kRemotePeer
            || responderChallenge.size() != SC_AUTH_NONCE_BYTES) return std::nullopt;
        auto proof = RustAuthV1::create_proof(
            secret_, kLocalPeer, kRemotePeer, responderChallenge);
        if (!proof) {
            wipe(proof.bytes);
            return std::nullopt;
        }
        if (!BCRYPT_SUCCESS(BCryptGenRandom(
                nullptr, localChallenge_.data(), static_cast<ULONG>(localChallenge_.size()),
                BCRYPT_USE_SYSTEM_PREFERRED_RNG))) {
            wipe(proof.bytes);
            return std::nullopt;
        }
        std::copy(responderChallenge.begin(), responderChallenge.end(),
                  responderChallenge_.begin());
        challengesReady_ = true;
        AuthProof output{.proof = proof.bytes, .localChallenge = localChallenge_};
        wipe(proof.bytes);
        return output;
    }

    bool verify_mutual_proof(
        std::string_view peerId,
        std::span<const std::uint8_t> localChallenge,
        std::span<const std::uint8_t> proof
    ) override {
        return active_ && challengesReady_ && peerId == kRemotePeer
            && localChallenge.size() == localChallenge_.size()
            && std::equal(localChallenge.begin(), localChallenge.end(), localChallenge_.begin())
            && RustAuthV1::verify_proof(
                   proof, secret_, kRemotePeer, kLocalPeer, localChallenge)
                == RustAuthV1Status::success;
    }

    std::optional<RustSecureRecordMaterial> record_material(
        std::string_view peerId
    ) override {
        if (!active_ || !challengesReady_ || peerId != kRemotePeer) return std::nullopt;
        return RustSecureRecordMaterial{
            .pairSecret = secret_,
            .responderChallenge = responderChallenge_,
            .initiatorChallenge = localChallenge_,
        };
    }

    bool write_credential(std::string_view) override { return false; }

    void reset() noexcept override {
        wipe(secret_);
        wipe(enrollmentPrivate_);
        wipe(responderChallenge_);
        wipe(localChallenge_);
        active_ = false;
        challengesReady_ = false;
        wiped_.store(true, std::memory_order_release);
    }

    bool wiped() const noexcept { return wiped_.load(std::memory_order_acquire); }

private:
    std::array<std::uint8_t, 32> secret_{};
    std::array<std::uint8_t, 32> enrollmentPrivate_{};
    std::array<std::uint8_t, 32> responderChallenge_{};
    std::array<std::uint8_t, 32> localChallenge_{};
    std::atomic<bool> wiped_{false};
    bool active_ = false;
    bool challengesReady_ = false;
};

class ObservedSourceSession final : public WindowsSourceSessionPort {
public:
    ObservedSourceSession(
        std::string localPeerId,
        std::string deviceName,
        SourceVideoConfig videoConfig,
        std::shared_ptr<SourceAuthenticator> authenticator,
        SourceSessionCallbacks callbacks,
        std::uint64_t generation,
        LabObserver& observer
    ) : observer_(observer), session_(
            std::move(localPeerId), std::move(deviceName), videoConfig,
            std::move(authenticator), observe(std::move(callbacks), observer), generation) {}

    void start() override { session_.start(); }
    void stop() override { session_.stop(); }
    void transport_opened(std::uint64_t operation) override {
        session_.transport_opened(operation);
    }
    void transport_closed() override { session_.transport_closed(); }
    void transport_failed() override { session_.transport_failed(); }
    void handshake_timer_fired(std::uint64_t token) override {
        session_.handshake_timer_fired(token);
    }
    void ingest(std::span<const std::uint8_t> bytes) override { session_.ingest(bytes); }
    bool records_active() const noexcept override { return session_.records_active(); }
    bool can_accept_video() const noexcept override { return session_.can_accept_video(); }
    bool send_video(
        std::span<const std::uint8_t> annexB,
        std::uint64_t sourceFrameId,
        std::uint32_t captureTimeMs,
        bool keyframe
    ) override {
        const bool sent = session_.send_video(annexB, sourceFrameId, captureTimeMs, keyframe);
        if (sent) ++observer_.encoded;
        return sent;
    }

private:
    static SourceSessionCallbacks observe(SourceSessionCallbacks callbacks, LabObserver& observer) {
        if (observer.counts) observer.counts->observe_writer(callbacks);
        auto downstream = std::move(callbacks.onReceiverProgress);
        callbacks.onReceiverProgress = [&observer, downstream = std::move(downstream)](
                                           const ScReceiverProgressWireV1& progress
                                       ) mutable {
            observer.on_progress(progress);
            if (downstream) downstream(progress);
        };
        return callbacks;
    }

    LabObserver& observer_;
    SourceSession session_;
};

class SyntheticCapture final {
public:
    SyntheticCapture() { initialize_texture(); }

    bool start(
        HMONITOR monitor,
        std::uint64_t generation,
        WindowsSourceCapture::FrameCallback callback
    ) {
        std::scoped_lock lock(mutex_);
        if (monitor == nullptr || generation == 0 || !callback || running_) return false;
        generation_ = generation;
        callback_ = std::move(callback);
        running_ = true;
        stopped_ = false;
        return true;
    }

    void stop() noexcept {
        std::scoped_lock lock(mutex_);
        running_ = false;
        callback_ = {};
        stopped_ = true;
    }

    bool emit(std::uint64_t sourceFrameId, std::int64_t timestamp100ns) {
        WindowsSourceCapture::FrameCallback callback;
        ComPtr<ID3D11Texture2D> texture;
        std::uint64_t generation = 0;
        {
            std::scoped_lock lock(mutex_);
            if (!running_ || !callback_ || sourceFrameId != kFirstFrameId + emitted_) return false;
            callback = callback_;
            texture = texture_;
            generation = generation_;
            ++emitted_;
        }
        callback(WindowsSourceFrame{
            generation,
            sourceFrameId,
            kWidth,
            kHeight,
            DXGI_MODE_ROTATION_IDENTITY,
            timestamp100ns,
            std::move(texture),
            0,
        });
        return true;
    }

    bool started() const noexcept {
        std::scoped_lock lock(mutex_);
        return running_ && callback_ != nullptr;
    }

    bool stopped() const noexcept {
        std::scoped_lock lock(mutex_);
        return stopped_ && !running_ && callback_ == nullptr;
    }

    std::uint64_t emitted() const noexcept {
        std::scoped_lock lock(mutex_);
        return emitted_;
    }

private:
    void initialize_texture() {
        const D3D_FEATURE_LEVEL levels[]{
            D3D_FEATURE_LEVEL_11_1,
            D3D_FEATURE_LEVEL_11_0,
        };
        D3D_FEATURE_LEVEL selected{};
        ComPtr<ID3D11DeviceContext> context;
        HRESULT result = D3D11CreateDevice(
            nullptr, D3D_DRIVER_TYPE_HARDWARE, nullptr, D3D11_CREATE_DEVICE_BGRA_SUPPORT,
            levels, static_cast<UINT>(std::size(levels)), D3D11_SDK_VERSION,
            &device_, &selected, &context);
        if (FAILED(result)) {
            result = D3D11CreateDevice(
                nullptr, D3D_DRIVER_TYPE_WARP, nullptr, D3D11_CREATE_DEVICE_BGRA_SUPPORT,
                levels, static_cast<UINT>(std::size(levels)), D3D11_SDK_VERSION,
                &device_, &selected, &context);
        }
        require(SUCCEEDED(result) && device_ && context,
                "test-owned D3D11 device is unavailable");

        D3D11_TEXTURE2D_DESC description{};
        description.Width = kWidth;
        description.Height = kHeight;
        description.MipLevels = 1;
        description.ArraySize = 1;
        description.Format = DXGI_FORMAT_B8G8R8A8_UNORM;
        description.SampleDesc.Count = 1;
        description.Usage = D3D11_USAGE_DEFAULT;
        require(SUCCEEDED(device_->CreateTexture2D(&description, nullptr, &texture_)) && texture_,
                "test-owned 320x240 BGRA texture creation failed");

        std::vector<std::uint8_t> pixels(kWidth * kHeight * 4);
        for (std::uint32_t y = 0; y < kHeight; ++y) {
            for (std::uint32_t x = 0; x < kWidth; ++x) {
                const auto offset = (static_cast<std::size_t>(y) * kWidth + x) * 4;
                pixels[offset] = static_cast<std::uint8_t>((x + y) & 0xffU);
                pixels[offset + 1] = static_cast<std::uint8_t>((x * 3 + y) & 0xffU);
                pixels[offset + 2] = static_cast<std::uint8_t>((x + y * 5) & 0xffU);
                pixels[offset + 3] = 0xffU;
            }
        }
        context->UpdateSubresource(texture_.Get(), 0, nullptr, pixels.data(), kWidth * 4, 0);
        context->Flush();
    }

    mutable std::mutex mutex_;
    ComPtr<ID3D11Device> device_;
    ComPtr<ID3D11Texture2D> texture_;
    WindowsSourceCapture::FrameCallback callback_;
    std::uint64_t generation_ = 0;
    std::uint64_t emitted_ = 0;
    bool running_ = false;
    bool stopped_ = false;
};

WindowsSourceRuntimeConfig make_config(
    LabObserver& observer,
    const std::shared_ptr<SourceAuthenticator>& authenticator,
    std::uint32_t width,
    std::uint32_t height
) {
    WindowsSourceRuntimeConfig config;
    config.localPeerId = std::string(kLocalPeer);
    config.deviceName = "Windows Android Lab Source";
    config.videoConfig = SourceVideoConfig{width, height, kFrameRate, 1};
    config.authenticator = authenticator;
    // This test-only authority is constructed only after the complete explicit CLI is present.
    config.callbacks.onState = [&observer](WindowsSourceRuntimeState state) {
        observer.on_state(state);
    };
    config.callbacks.onIdle = [&observer] { observer.on_idle(); };
    config.callbacks.onLog = [&observer](std::string message) {
        observer.on_log(std::move(message));
    };
    config.effects.makeSession = [&observer](
        std::string localPeerId,
        std::string deviceName,
        SourceVideoConfig videoConfig,
        std::shared_ptr<SourceAuthenticator> sourceAuthenticator,
        SourceSessionCallbacks callbacks,
        std::uint64_t generation
    ) -> std::unique_ptr<WindowsSourceSessionPort> {
        return std::make_unique<ObservedSourceSession>(
            std::move(localPeerId), std::move(deviceName), videoConfig,
            std::move(sourceAuthenticator), std::move(callbacks), generation, observer);
    };
    config.firstLifecycleGeneration = 1;
    config.firstRecoveryRequestId = 1;
    return config;
}

void install_synthetic_capture(
    WindowsSourceRuntimeConfig& config,
    const std::shared_ptr<SyntheticCapture>& capture
) {
    config.effects.startCapture = [capture](
        HMONITOR monitor,
        std::uint64_t generation,
        WindowsSourceCapture::FrameCallback callback,
        WindowsSourceCapture::TerminalCallback
    ) {
        return capture->start(monitor, generation, std::move(callback));
    };
    config.effects.stopCapture = [capture] { capture->stop(); };
}

void wait_for_presented_signal(
    const std::filesystem::path& signal,
    LabObserver& observer,
    LabObserver::Deadline deadline
) {
    while (std::chrono::steady_clock::now() < deadline) {
        observer.throw_if_failed();
        std::error_code error;
        const bool exists = std::filesystem::exists(signal, error);
        if (error) throw std::runtime_error("presented signal read failed: " + error.message());
        if (exists) {
            const bool regular = std::filesystem::is_regular_file(signal, error);
            if (error || !regular) throw std::runtime_error("presented signal is not a file");
            return;
        }
        std::this_thread::sleep_for(50ms);
    }
    throw std::runtime_error("timed out waiting for Android Presented=10 sentinel");
}

int run_synthetic(const Options& options) {
    const auto deadline = std::chrono::steady_clock::now() + kRunTimeout;
    LabObserver observer;
    auto capture = std::make_shared<SyntheticCapture>();
    auto authenticator = std::make_shared<LabSourceAuthenticator>();
    auto config = make_config(observer, authenticator, kWidth, kHeight);
    install_synthetic_capture(config, capture);
    WindowsSourceRuntime runtime(std::move(config));
    const WindowsSourceShareIntent intent{
        .endpoint = {options.host, options.port},
        .monitor = {
            reinterpret_cast<HMONITOR>(static_cast<ULONG_PTR>(1)),
            kWidth,
            kHeight,
            DXGI_MODE_ROTATION_IDENTITY,
        },
    };
    require(runtime.share(intent, true), "Windows Source lab share was not accepted");
    observer.wait_ready(deadline);
    require(capture->started(), "synthetic capture did not start after canonical Ready");

    constexpr std::int64_t firstTimestamp100ns = 10'000'000;
    constexpr std::int64_t frameDuration100ns = 333'333;
    for (std::uint64_t offset = 0; offset < kFrameCount; ++offset) {
        const auto frameId = kFirstFrameId + offset;
        const auto progressCount = offset + 1;
        observer.expect_progress(progressCount, static_cast<std::uint32_t>(frameId));
        require(capture->emit(
                    frameId,
                    firstTimestamp100ns
                        + static_cast<std::int64_t>(offset) * frameDuration100ns),
                "synthetic capture rejected the next paced frame");
        observer.wait_progress(
            progressCount, static_cast<std::uint32_t>(frameId), deadline);
    }
    observer.assert_final_progress();

    // Presented is deliberately absent from ScReceiverProgressWireV1. Root creates this sentinel
    // only after Android instrumentation independently observes Presented=10 for frame 90010.
    wait_for_presented_signal(options.presentedSignal, observer, deadline);

    observer.throw_if_failed();
    observer.expect_normal_stop();
    require(runtime.stop(), "Windows Source lab stop was not accepted");
    observer.wait_idle(deadline);
    const auto snapshot = runtime.snapshot();
    require(snapshot.state == WindowsSourceRuntimeState::idle
                && !snapshot.transportRunning && !snapshot.captureRunning
                && !snapshot.encoderRunning,
            "Windows Source did not reach idle after native transport close");
    require(capture->stopped() && capture->emitted() == kFrameCount,
            "synthetic capture did not stop after exactly ten frames");
    authenticator->reset();
    require(authenticator->wiped(), "test pair secret was not wiped");

    std::cout << "ok: Windows->Android canonical media lab PASS "
                 "wire=4x10 final=90010 presented-signal=observed\n";
    return 0;
}

// The installed app must approve a new test peer via its ordinary prompt.
// The driver retains no pairing between runs and never opens the production store.
class EphemeralSource final : public SourceAuthenticator {
public:
    explicit EphemeralSource(const std::string& peer) : live_(peer, L".") {}

    std::optional<std::array<std::uint8_t, 65>> local_enrollment_public_key() override {
        return live_.local_enrollment_public_key();
    }
    CredentialState load_credential(std::string_view) override { return CredentialState::missing; }
    bool open_enrollment(
        std::string_view peer, std::span<const std::uint8_t> key,
        std::span<const std::uint8_t> sealed, std::span<const std::uint8_t> salt,
        std::span<const std::uint8_t> nonce
    ) override {
        return live_.open_enrollment(peer, key, sealed, salt, nonce);
    }
    std::optional<AuthProof> create_auth_proof(
        std::string_view peer, std::span<const std::uint8_t> nonce
    ) override {
        return live_.create_auth_proof(peer, nonce);
    }
    bool verify_mutual_proof(
        std::string_view peer, std::span<const std::uint8_t> nonce, std::span<const std::uint8_t> proof
    ) override {
        return live_.verify_mutual_proof(peer, nonce, proof);
    }
    std::optional<RustSecureRecordMaterial> record_material(std::string_view peer) override {
        return live_.record_material(peer);
    }
    bool write_credential(std::string_view peer) override {
        auto material = live_.record_material(peer);
        if (!material) return false;
        material->zeroize();
        return true;
    }
    void reset() noexcept override { live_.reset(); }

private:
    CngSourceAuthenticator live_;
};

int run_desktop_soak(const Options& options) {
    using Clock = std::chrono::steady_clock;
    require((options.realWgcMonitorIndex.has_value() != options.testWindow)
                && options.host == "127.0.0.1" && options.soakSeconds
                && *options.soakSeconds >= 15 && *options.soakSeconds <= 7200
                && options.stopFile.is_absolute() && options.stopFile.has_filename()
                && std::filesystem::is_directory(options.stopFile.parent_path())
                && !std::filesystem::exists(options.stopFile) && options.presentedSignal.empty(),
            "invalid desktop soak arguments or stale stop file");
    require_real_wgc_interactive_session();
    SetProcessDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2);
    const auto monitor = options.testWindow ? RealWgcMonitor{}
        : select_real_wgc_monitor(*options.realWgcMonitorIndex);
    RealWgcMarkerWindow marker(options.testWindow ? nullptr : &monitor, options.fullHd);
    const auto width = !options.testWindow ? monitor.width :
        options.fullHd ? RealWgcMarkerWindow::hdWidth : RealWgcMarkerWindow::testWidth;
    const auto height = !options.testWindow ? monitor.height :
        options.fullHd ? RealWgcMarkerWindow::hdHeight : RealWgcMarkerWindow::testHeight;
    GUID guid{};
    require(SUCCEEDED(CoCreateGuid(&guid)), "test peer identity unavailable");
    const auto* bytes = reinterpret_cast<const unsigned char*>(&guid);
    std::string local("wgc-lab-");
    constexpr char hex[] = "0123456789abcdef";
    for (std::size_t i = 0; i < sizeof(guid); ++i) {
        local += hex[bytes[i] >> 4];
        local += hex[bytes[i] & 15];
    }
    LabObserver observer(true, options.testWindow);
    auto auth = std::make_shared<EphemeralSource>(local);
    auto config = make_config(observer, auth, width, height);
    config.localPeerId = local;
    config.deviceName = "Desktop lab " + local.substr(local.size() - 8);
    config.videoConfig.refreshRate = 60;
    if (options.testWindow) {
        config.preferHardwareEncoder = options.encoder != "software";
        observer.counts->observe_encoder(config.effects);
        config.callbacks.onEncoderPath = [&observer](const auto& report) { observer.encoder_path(report); };
        config.callbacks.onPacingFeedback = [&observer](const auto& feedback) {
            observer.counts->observe_pacing(feedback);
        };
        auto capture = std::make_shared<WindowsSourceCapture>();
        config.effects.startCapture = [capture, &observer, window = marker.handle(), rate = config.videoConfig.refreshRate](
            HMONITOR, std::uint64_t generation, WindowsSourceCapture::FrameCallback callback,
            WindowsSourceCapture::TerminalCallback terminal) {
            return capture->start_owned_window(
                window, generation, [&observer, callback = std::move(callback)](WindowsSourceFrame frame) {
                    observer.remember(frame);
                    callback(std::move(frame));
                }, std::move(terminal), rate);
        };
        config.effects.stopCapture = [capture] { capture->stop_and_drain(); };
    }
    std::cout << "PAIR_CHECK " << config.deviceName
              << (options.testWindow ? " target=owned-window" :
                  " monitor=" + std::to_string(*options.realWgcMonitorIndex))
              << " width=" << width << " height=" << height << std::endl;
    WindowsSourceRuntime runtime(std::move(config));
    const WindowsSourceShareIntent intent{
        {options.host, options.port},
        {options.testWindow ? MonitorFromWindow(marker.handle(), MONITOR_DEFAULTTONEAREST)
                            : monitor.handle,
         width, height, monitor.rotation, monitor.deviceName},
    };
    require(runtime.share(intent, true), "source rejected desktop soak");
    const auto startup = Clock::now();
    auto lastReport = startup;
    auto lastProgress = startup;
    std::optional<Clock::time_point> first;
    std::uint64_t count = 0, tick = 0;
    std::uint64_t startTick = 0, startCaptured = 0, startEncoded = 0, startRendered = 0;
    for (;;) {
        if (std::filesystem::exists(options.stopFile)) {
            throw std::runtime_error("cancelled by local stop file");
        }
        observer.throw_if_failed();
        marker.advance_and_flush(++tick);
        const auto now = Clock::now();
        const auto progress = observer.progress();
        const auto& stages = progress.stage_counts;
        require(first ? now - lastProgress < 15s : now - startup < 100s,
                "receiver progress deadline expired");
        if (stages[3] > count) {
            require(progress.session_generation && stages[0] >= stages[1]
                    && stages[1] >= stages[2] && stages[2] >= stages[3],
                    "inconsistent receiver progress");
            if (!first) {
                first = now;
                startTick = tick;
                startCaptured = observer.captured;
                startEncoded = observer.encoded;
                startRendered = stages[3];
            }
            count = stages[3];
            lastProgress = now;
        }
        // Waiting after the last report never adds to measured streaming time.
        const auto elapsed = first ? lastProgress - *first : Clock::duration::zero();
        const bool done = elapsed >= std::chrono::seconds(*options.soakSeconds);
        if (done || now - lastReport >= 5s) {
            require_real_wgc_interactive_session();
            if (!options.testWindow) {
                require(WindowsSourceView::monitor_available(intent.monitor), "display changed");
            }
            std::cout << "SOAK elapsedMs="
                      << std::chrono::duration_cast<std::chrono::milliseconds>(elapsed).count()
                      << " complete=" << stages[0] << " submitted=" << stages[1]
                      << " output=" << stages[2] << " renderCalled=" << stages[3]
                      << " lastId=" << progress.latest_source_frame_ids[3];
            if (options.testWindow) {
                if (first) {
                    std::cout << " animationDelta=" << tick - startTick
                              << " captureDelta=" << observer.captured - startCaptured
                              << " encodedDelta=" << observer.encoded - startEncoded
                              << " renderDelta=" << count - startRendered;
                }
                observer.print_counts(std::cout);
                observer.print_age(false);
            }
            std::cout << std::endl;
            lastReport = now;
        }
        if (done) break;
        // DwmFlush already synchronizes the test marker with the compositor.
        if (!options.fullRate) std::this_thread::sleep_for(50ms);
    }
    require(observer.progress_at_least(kFrameCount), "insufficient frame progress");
    observer.throw_if_failed();
    observer.expect_normal_stop();
    require(runtime.stop(), "desktop soak stop was not accepted");
    observer.wait_idle(Clock::now() + 12s);
    const auto final = runtime.snapshot();
    require(final.state == WindowsSourceRuntimeState::idle && !final.captureRunning
            && !final.encoderRunning && !final.transportRunning, "desktop soak did not drain");
    auth->reset();
    if (options.encoder == "hardware") {
        require(observer.hardware && !observer.fallback && observer.drained,
                "hardware output and clean drain required");
    }
    if (options.encoder == "software") require(!observer.hardware, "unexpected hardware selection");
    if (observer.counts) require(observer.counts->drained(), "native encoder drain failed");
    std::cout << "PASS realWgc=1 idle=1 physicalScanout=false";
    if (options.testWindow) {
        observer.print_counts(std::cout);
        observer.print_age(true);
    }
    std::cout << std::endl;
    return 0;
}

int run_real_wgc(const Options& options, std::uint32_t monitorIndex) {
    require_real_wgc_interactive_session();
    const auto monitor = select_real_wgc_monitor(monitorIndex);
    RealWgcMarkerWindow marker(&monitor);
    const auto deadline = std::chrono::steady_clock::now() + kRunTimeout;
    LabObserver observer(true);
    auto authenticator = std::make_shared<LabSourceAuthenticator>();
    auto config = make_config(observer, authenticator, monitor.width, monitor.height);
    WindowsSourceRuntime runtime(std::move(config));
    const WindowsSourceShareIntent intent{
        .endpoint = {options.host, options.port},
        .monitor = {
            monitor.handle,
            monitor.width,
            monitor.height,
            monitor.rotation,
            monitor.deviceName,
        },
    };
    require(runtime.share(intent, true), "real WGC Source lab share was not accepted");
    observer.wait_ready(deadline);

    std::uint64_t markerFrame = 1;
    while (std::chrono::steady_clock::now() < deadline
           && !observer.progress_at_least(kFrameCount)) {
        observer.throw_if_failed();
        marker.advance_and_flush(markerFrame++);
    }
    observer.throw_if_failed();
    require(observer.progress_at_least(kFrameCount),
            "timed out waiting for four canonical receiver stages to reach ten");

    // Root creates the sentinel only after Android reports all five local stages at count ten,
    // including Presented for the production-assigned WGC frame sequence.
    wait_for_presented_signal(options.presentedSignal, observer, deadline);

    observer.throw_if_failed();
    observer.expect_normal_stop();
    require(runtime.stop(), "real WGC Source lab stop was not accepted");
    observer.wait_idle(deadline);
    const auto snapshot = runtime.snapshot();
    require(snapshot.state == WindowsSourceRuntimeState::idle
                && !snapshot.transportRunning && !snapshot.captureRunning
                && !snapshot.encoderRunning,
            "real WGC Source did not reach idle after native transport close");
    authenticator->reset();
    require(authenticator->wiped(), "test pair secret was not wiped");

    std::cout << "ok: Windows real-WGC->Android media lab PASS "
                 "wire>=4x10 presented-signal=observed\n";
    return 0;
}

}  // namespace

int run(const Options& options) {
    if (options.soakSeconds) return run_desktop_soak(options);
    std::error_code signalError;
    if (std::filesystem::exists(options.presentedSignal, signalError)) {
        throw std::runtime_error("presented signal already exists before the lab run");
    }
    if (signalError) {
        throw std::runtime_error("presented signal preflight failed: " + signalError.message());
    }
    if (options.realWgcMonitorIndex) {
        return run_real_wgc(options, *options.realWgcMonitorIndex);
    }
    return run_synthetic(options);
}

}  // namespace superconnect::windows_android_lab

#endif
