// Opt-in, single-session receiver for an isolated Android emulator. No production
// profile, saved keys, keyboard hooks, desktop capture or visible windows.
#ifdef _WIN32
#include <winsock2.h>
#include <windows.h>

#include "core/rust_auth_v1.hpp"
#include "product/windows_product_composition.hpp"
#include "win/cng_receiver_authenticator.hpp"
#include "win/windows_product_admission.hpp"
#include "win/windows_receiver_identity.hpp"
#include "win/windows_receiver_server.hpp"
#include "win/windows_video_pipeline.hpp"

#include <algorithm>
#include <array>
#include <atomic>
#include <chrono>
#include <cstdint>
#include <filesystem>
#include <iostream>
#include <memory>
#include <mutex>
#include <optional>
#include <span>
#include <stdexcept>
#include <string>
#include <string_view>
#include <thread>
#include <utility>
#include <vector>

namespace {
using namespace superconnect;
using namespace std::chrono_literals;
using Clock = std::chrono::steady_clock;
namespace fs = std::filesystem;

std::mutex output;

template<class... Values>
void line(const Values&... values) {
    std::scoped_lock lock(output);
    (std::cout << ... << values) << std::endl;
}

struct Options {
    std::uint16_t port = 0;
    std::wstring expected;
    bool matchId = false;
    fs::path approval;
    unsigned soakSeconds = 0;
};

Options parse(int argc, wchar_t** argv) {
    Options out;
    if ((argc != 8 && argc != 10) || std::wstring_view(argv[1]) != L"--run") return {};
    for (int i = 2; i < argc; i += 2) {
        const std::wstring_view key(argv[i]), value(argv[i + 1]);
        if (value.empty()) return {};
        if (key == L"--port" && !out.port) {
            if (value.size() > 5 || value.find_first_not_of(L"0123456789") != value.npos) return {};
            const auto port = std::stoul(std::wstring(value));
            if (port < 1024 || port > 65535) return {};
            out.port = static_cast<std::uint16_t>(port);
        } else if ((key == L"--expect-id" || key == L"--expect-name") && out.expected.empty()) {
            if (value.size() > 256 || value.find_first_not_of(L" \t\r\n") == value.npos) return {};
            out.expected = value;
            out.matchId = key == L"--expect-id";
        } else if (key == L"--approve-file" && out.approval.empty()) {
            out.approval = value;
        } else if (key == L"--soak-seconds" && out.soakSeconds == 0) {
            if (value.size() > 4 || value.find_first_not_of(L"0123456789") != value.npos) return {};
            const auto duration = std::stoul(std::wstring(value));
            if (duration < 15 || duration > 7200) return {};
            out.soakSeconds = duration;
        } else return {};
    }
    if (out.expected.empty() || !out.approval.is_absolute() || !out.approval.has_filename()
        || !fs::is_directory(out.approval.parent_path()) || fs::exists(out.approval)) return {};
    return out;
}

std::string ephemeral_id() {
    GUID guid{};
    wchar_t buffer[40]{};
    if (FAILED(CoCreateGuid(&guid)) || StringFromGUID2(guid, buffer, 40) != 39) {
        throw std::runtime_error("lab-identity");
    }
    std::string result(36, '\0');
    if (WideCharToMultiByte(CP_UTF8, WC_ERR_INVALID_CHARS, buffer + 1, 36,
            result.data(), 36, nullptr, nullptr) != 36) throw std::runtime_error("lab-identity");
    return result;
}

enum class Decision { pending, approve, refuse };

Decision poll_consent(const fs::path& path) {
    // Read the same regular file we validated. A short, bounded read makes
    // arbitrary marker contents ineligible, even with a valid prefix.
    const auto handle = CreateFileW(path.c_str(), GENERIC_READ, FILE_SHARE_READ, nullptr,
                                    OPEN_EXISTING, FILE_FLAG_OPEN_REPARSE_POINT, nullptr);
    if (handle == INVALID_HANDLE_VALUE) {
        const auto err = GetLastError();
        return (err == ERROR_FILE_NOT_FOUND || err == ERROR_SHARING_VIOLATION)
            ? Decision::pending : Decision::refuse;
    }
    BY_HANDLE_FILE_INFORMATION info{};
    std::array<char, 10> bytes{};
    DWORD size = 0;
    const bool valid = GetFileType(handle) == FILE_TYPE_DISK
        && GetFileInformationByHandle(handle, &info)
        && !(info.dwFileAttributes & (FILE_ATTRIBUTE_DIRECTORY | FILE_ATTRIBUTE_REPARSE_POINT))
        && ReadFile(handle, bytes.data(), static_cast<DWORD>(bytes.size()), &size, nullptr);
    CloseHandle(handle);
    if (!valid) return Decision::refuse;
    if (size == 0) return Decision::pending;
    const std::string_view value(bytes.data(), size);
    return value == "APPROVE" || value == "APPROVE\r\n" || value == "APPROVE\n"
        ? Decision::approve : Decision::refuse;
}

struct Observation {
    std::atomic<bool> cancelled = false;
    std::atomic<bool> disconnected = false;
    std::atomic<bool> mediaReady = false;
    std::atomic<bool> requested = false;
    std::atomic<std::uint64_t> session = 0;
    std::atomic<unsigned> keyframeRequests = 0;
    std::atomic<unsigned> configs = 0;
    std::atomic<unsigned> outputs = 0;
    std::atomic<unsigned> recoveryAnchors = 0;
    std::atomic<const char*> error = nullptr;
    explicit Observation(unsigned requiredSeconds) :
        required(std::chrono::seconds(requiredSeconds)), deadline(Clock::now() + 180s + required) {}
    const std::chrono::seconds required;
    const Clock::time_point deadline;
    std::chrono::microseconds largestRenderGap{};

    bool sustained() const {
        return required == 0s || (lastRenderUs > firstRenderUs && firstRenderUs > 0
            && std::chrono::microseconds(lastRenderUs - firstRenderUs) >= required
            && largestRenderGap < 15s);
    }

    void fail(const char* message) {
        const char* expected = nullptr;
        if (error.compare_exchange_strong(expected, message)) line("FAIL reason=", message);
        cancelled = true;
    }

    bool approve(const Options& options, std::string_view peer, std::string_view name) {
        // A marker from a previous request (even a matching one) is never valid.
        std::error_code ec;
        if (requested.exchange(true) || options.expected != windows_wide(options.matchId ? peer : name)
            || fs::exists(options.approval, ec) || ec) {
            fail("unexpected-pairing-request");
            return false;
        }
        line("PAIR_REQUEST matched=1");
        const auto until = (std::min)(deadline, Clock::now() + 65s);
        while (!cancelled && Clock::now() < until) {
            const auto decision = poll_consent(options.approval);
            if (decision == Decision::refuse) break;
            if (decision == Decision::approve) return !cancelled && Clock::now() < until;
            std::this_thread::sleep_for(50ms);
        }
        fail("consent-denied-or-expired");
        return false;
    }

    void observe(std::uint64_t owner, const ScReceiverProgressSnapshotV1& progress) {
        if (owner == 0 || owner != session || disconnected || cancelled) return;
        if (progress.struct_size != sizeof(progress) || progress.api_version != SC_API_VERSION_V1
            || progress.session_generation == 0) {
            fail("invalid-progress-header");
            return;
        }
        if (progress.phase == SC_RECEIVER_PROGRESS_PHASE_FATAL) {
            line("MEDIA_FATAL reason=", progress.fatal_reason);
            fail("media");
            return;
        }
        const auto& n = progress.stage_counts;
        const auto& id = progress.latest_source_frame_ids;
        std::scoped_lock lock(progressMutex);
        if (required != 0s && latest.session_generation != 0
            && progress.session_generation != latest.session_generation) {
            fail("session-replaced");
            return;
        }
        if (progress.session_generation < latest.session_generation ||
            progress.latest_event_at_us < latest.latest_event_at_us) return;
        const auto previous = latest.stage_counts[3];
        for (std::size_t i = 0; i < SC_RECEIVER_PROGRESS_STAGE_COUNT; ++i) {
            if (n[i] < latest.stage_counts[i]) return;
        }
        latest = progress;
        if (n[3] == previous) return;
        if (n[0] < n[1] || n[1] < n[2] || n[2] < n[3] || !id[3]) {
            fail("invalid-stage-order");
            return;
        }
        // The last observation on this pipeline is RenderCalled. It does not
        // establish optical presentation or a change in the displayed pixels.
        const auto renders = n[3];
        if (!firstRenderUs) firstRenderUs = progress.latest_observed_at_us[3];
        const auto observed = progress.latest_observed_at_us[3];
        if (lastRenderUs && observed >= lastRenderUs) {
            largestRenderGap = (std::max)(largestRenderGap,
                std::chrono::microseconds(observed - lastRenderUs));
        }
        lastRenderUs = observed;
        if (renders == 1 || (previous < 10 && renders >= 10) || renders % 60 == 0) {
            line("PROGRESS complete=", n[0], " submitted=", n[1], " output=", n[2],
                 " renderCalled=", n[3], " presented=", n[4], " last=", id[3]);
        }
        if (renders >= 10 && !mediaReady.exchange(true)) {
            line("MEDIA_READY renderCalled=", renders, " last=", id[3], " physicalScanout=false");
        }
    }

    // Called only after joining network and media workers.
    void summary() const {
        const auto& n = latest.stage_counts;
        const auto elapsed = lastRenderUs >= firstRenderUs ? lastRenderUs - firstRenderUs : 0;
        line("SUMMARY complete=", n[0], " submitted=", n[1], " output=", n[2],
             " renderCalled=", n[3], " presented=", n[4], " renderSpanUs=", elapsed,
             " maxGapUs=", largestRenderGap.count(), " requiredSeconds=", required.count(),
             " recoveries=", latest.recovery_count, " resets=", latest.reset_count,
             " recoveryAnchors=", recoveryAnchors.load(), " keyframeRequests=", keyframeRequests.load(),
             " configurations=", configs.load());
    }

private:
    std::mutex progressMutex;
    ScReceiverProgressSnapshotV1 latest{};
    std::uint64_t firstRenderUs = 0;
    std::uint64_t lastRenderUs = 0;
};

// Only the storage lifetime differs from production. CNG owns the one in-memory
// secret. The admission write commits that live candidate until reset, with no
// durable credential or trusted-local shortcut on either side.
class SingleSessionAuth final : public ReceiverAuthenticator {
public:
    SingleSessionAuth(const std::string& local, const Options& options, Observation& state)
        // "." deliberately fails CNG's credential-root validation. Even an
        // accidental disk operation would have no path to the user's peer store.
        : cng_(local, [&state, &options](auto peer, auto name) {
            return state.approve(options, peer, name);
        }, L".") {}

    CredentialState load_credential(std::string_view peer) override {
        if (!RustAuthV1::validate_peer_id(peer) || !candidate_.empty()) return CredentialState::unavailable;
        return CredentialState::missing;
    }
    bool approve_enrollment(std::string_view peer, std::string_view name) override {
        if (!cng_.approve_enrollment(peer, name)) return false;
        candidate_ = peer;
        return true;
    }
    std::optional<AuthChallenge> prepare_enrollment(std::string_view peer,
            std::span<const std::uint8_t> key) override {
        if (peer.empty() || peer != candidate_) return std::nullopt;
        return cng_.prepare_enrollment(peer, key);
    }
    std::optional<AuthChallenge> generate_challenge(std::string_view) override {
        return std::nullopt; // This fixture has no previously stored peers.
    }
    bool verify_peer(std::string_view peer, std::span<const std::uint8_t> nonce,
                     std::span<const std::uint8_t> proof) override {
        verified_ = !peer.empty() && peer == candidate_ && cng_.verify_peer(peer, nonce, proof);
        return verified_;
    }
    bool write_credential(std::string_view peer) override {
        if (!verified_ || committed_ || candidate_ != peer) return false;
        committed_ = true;
        return true;
    }
    std::optional<std::array<std::uint8_t, SC_AUTH_PROOF_BYTES>> create_mutual_proof(
            std::string_view peer, std::span<const std::uint8_t> nonce) override {
        if (!committed_ || candidate_ != peer) return std::nullopt;
        return cng_.create_mutual_proof(peer, nonce);
    }
    std::optional<RustSecureRecordMaterial> record_material(std::string_view peer) override {
        if (!committed_ || candidate_ != peer) return std::nullopt;
        return cng_.record_material(peer);
    }
    void reset() noexcept override {
        cng_.reset();
        candidate_.clear();
        verified_ = committed_ = false;
    }

private:
    CngReceiverAuthenticator cng_;
    std::string candidate_;
    bool verified_ = false;
    bool committed_ = false;
};

void pump() {
    MSG message{};
    while (PeekMessageW(&message, nullptr, 0, 0, PM_REMOVE)) {
        TranslateMessage(&message);
        DispatchMessageW(&message);
    }
    MsgWaitForMultipleObjects(0, nullptr, FALSE, 15, QS_ALLINPUT);
}

int run(HWND window, const Options& options) {
    const auto& product = windows_product_composition();
    if (product.internalTest || !windows_product_profile_valid()) return 1;
    const auto identity = ephemeral_id();
    Observation state(options.soakSeconds);
    auto auth = std::make_shared<SingleSessionAuth>(identity, options, state);
    std::unique_ptr<WindowsReceiverServer> server;
    WindowsVideoPipeline pipeline(
        window,
        [&](std::uint64_t owner) { ++state.keyframeRequests; server->request_keyframe(owner); },
        [&](auto owner, const ReceiverProgressProjection& progress) {
            if (owner == state.session && progress.phase == ReceiverMediaProgressPhase::fatal) {
                line("MEDIA_FATAL reason=", static_cast<unsigned>(progress.fatalReason));
                state.fail("progress");
            }
        },
        [&](auto owner, const auto& progress) { state.observe(owner, progress); },
        [&](auto owner, auto decoder, const auto& progress, bool awaiting) {
            state.observe(owner, progress);
            server->publish_receiver_progress(owner, decoder, progress, awaiting);
        },
        [&](auto owner, const auto& id, auto stage) {
            static_cast<void>(server->complete_media_recovery(owner, id, stage));
        },
        [&](auto, bool zeroCopy) {
            if (state.outputs++ == 0) line("OUTPUT zeroCopy=", zeroCopy ? 1 : 0);
        });
    WindowsReceiverCallbacks callbacks{
        .onPresentation = [&](ReceiverPresentationEvent event) {
            using Fact = ReceiverPresentationFact;
            if (event.fact == Fact::sessionClosed || event.fact == Fact::sessionFailed)
                static_cast<void>(pipeline.end_session(event.generation));
            switch (event.fact) {
            case Fact::listenerListening:
                line("READY port=", options.port);
                break;
            case Fact::listenerFailed:
            case Fact::listenerRetryScheduled:
                state.fail("listener");
                break;
            case Fact::sessionReady: {
                using namespace capability_intent_v2_wire;
                const auto view = server->control_snapshot();
                if (view.generation != event.generation || !view.ready || !view.recordActive
                    || !view.binding || !view.binding->negotiated || !view.binding->intentV2
                    || view.binding->projection != CapabilityProjection::mirror
                    || view.binding->inputPolicy != CapabilityIntentV2InputPolicy::view_only
                    || view.binding->localRole != CapabilityMediaRole::receiver
                    || view.binding->peerRole != CapabilityMediaRole::host
                    || view.binding->sinkPresentation != CapabilityIntentV2SinkPresentation::windowed
                    || view.binding->topology != CapabilityIntentV2Topology::direct
                    || view.binding->transportPreference != CapabilityIntentV2TransportPreference::reliable
                    || state.session.exchange(event.generation) != 0) {
                    state.fail("unexpected-capability-or-record-state");
                    break;
                }
                line("AUTHENTICATED records=1 viewOnly=1");
                break;
            }
            case Fact::sessionFailed: state.fail("session"); break;
            case Fact::admissionRejected: state.fail("pairing"); break;
            default: break;
            }
        },
        .onLog = [](std::string) {},
        .onVideoConfig = [&](auto owner, const VideoConfig& cfg) {
            if (owner == 0 || state.session != owner) {
                state.fail("config-before-ready");
                return;
            }
            pipeline.configure(owner, cfg);
            ++state.configs;
            line("CONFIG width=", cfg.width, " height=", cfg.height, " fps=", cfg.refreshRate);
        },
        .onVideoFrame = [&](auto owner, std::vector<std::uint8_t> bytes, bool keyframe,
                            auto frame, auto epoch) {
            if (owner != state.session || !owner || state.cancelled) {
                windows_video_wipe_bytes(bytes);
                return;
            }
            pipeline.submit(owner, std::move(bytes), keyframe, frame, epoch);
        },
        .onRecoveryAnchor = [&](auto owner, const auto& id) {
            const auto result = pipeline.begin_media_recovery(owner, id);
            if (result == ReceiverMediaRecoveryArmResult::armed) ++state.recoveryAnchors;
            return result;
        },
        .onDisconnected = [&](auto owner) {
            if (owner == state.session && owner != 0) {
                line("DISCONNECTED");
                state.disconnected = true;
            }
        },
    };
    server = std::make_unique<WindowsReceiverServer>(
        identity, "Windows Android lab", windows_receiver_caps(window),
        product.authorizedCapabilities, product.capabilityIntentProductProfile,
        std::move(callbacks), auth, windows_product_profile_valid);
    if (!server->start(options.port, true)) {
        state.fail("start");
        return 1;
    }
    while (!state.cancelled && !state.disconnected && Clock::now() < state.deadline) pump();
    if (!state.error && !state.disconnected) state.fail("deadline");
    state.cancelled = true;
    std::atomic<bool> joined = false;
    std::jthread teardown([&] {
        server->stop();
        pipeline.stop();
        joined = true;
    });
    while (!joined) pump();
    teardown.join();
    auth->reset();
    state.summary();
    if (state.error || !state.disconnected || !state.mediaReady || !state.outputs || !state.sustained()) {
        if (!state.error) state.fail("insufficient-media");
        return 1;
    }
    line("PASS renderCalled>=10 physicalScanout=false");
    return 0;
}
} // namespace

int wmain(int argc, wchar_t** argv) {
    if (argc == 1) {
        std::cerr << "SKIP: requires --run --port PORT (--expect-name NAME | --expect-id ID) "
                     "--approve-file NEW_ABSOLUTE_PATH [--soak-seconds 15..7200]\n";
        return 77;
    }
    try {
        const auto options = parse(argc, argv);
        if (!options.port) {
            line("FAIL invalid options or stale consent file");
            return 1;
        }
        if (FAILED(CoInitializeEx(nullptr, COINIT_MULTITHREADED))) return 1;
        HWND window = CreateWindowExW(WS_EX_TOOLWINDOW, L"STATIC", L"Android receiver lab",
            WS_POPUP, 0, 0, 540, 960, nullptr, nullptr, GetModuleHandleW(nullptr), nullptr);
        const int result = window ? run(window, options) : 1;
        if (window) DestroyWindow(window);
        CoUninitialize();
        return result;
    } catch (...) {
        line("FAIL receiver startup");
        return 1;
    }
}
#else
int main() { return 77; }
#endif
