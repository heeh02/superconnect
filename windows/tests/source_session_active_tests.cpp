#include "core/receiver_session.hpp"
#include "core/frame_codec.hpp"
#include "core/rust_auth_v1.hpp"
#include "core/source_session.hpp"
#include "superconnect_collaboration_intent.h"

#include <algorithm>
#include <array>
#include <chrono>
#include <cstdlib>
#include <functional>
#include <future>
#include <mutex>
#include <deque>
#include <iostream>
#include <memory>
#include <optional>
#include <span>
#include <string>
#include <string_view>
#include <utility>
#include <vector>

namespace {

using namespace superconnect;

void require(bool condition, std::string_view message) {
    if (!condition) {
        std::cerr << "FAIL: " << message << '\n';
        std::exit(1);
    }
}

template<std::size_t Size>
std::array<std::uint8_t, Size> filled(std::uint8_t value) {
    std::array<std::uint8_t, Size> output{};
    output.fill(value);
    return output;
}

class FakeSourceAuthenticator final : public SourceAuthenticator {
public:
    std::optional<std::array<std::uint8_t, 65>> local_enrollment_public_key() override {
        return filled<65>(7);
    }

    CredentialState load_credential(std::string_view peerId) override {
        loadedPeer = peerId;
        return peerId == "receiver" ? CredentialState::present : CredentialState::unavailable;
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
        if (peerId != "receiver" || responderChallenge.size() != 32) return std::nullopt;
        auto proof = RustAuthV1::create_proof(secret, "source", peerId, responderChallenge);
        if (!proof) return std::nullopt;
        AuthProof output{.proof = proof.bytes, .localChallenge = filled<32>(2)};
        localChallenge = output.localChallenge;
        return output;
    }

    bool verify_mutual_proof(
        std::string_view peerId,
        std::span<const std::uint8_t> challenge,
        std::span<const std::uint8_t> proof
    ) override {
        return peerId == "receiver" && challenge.size() == 32 && proof.size() == 32
            && std::equal(challenge.begin(), challenge.end(), localChallenge.begin())
            && RustAuthV1::verify_proof(proof, secret, peerId, "source", challenge)
                == RustAuthV1Status::success;
    }

    std::optional<RustSecureRecordMaterial> record_material(
        std::string_view peerId
    ) override {
        if (peerId != "receiver") return std::nullopt;
        return RustSecureRecordMaterial{
            .pairSecret = secret,
            .responderChallenge = filled<32>(1),
            .initiatorChallenge = localChallenge,
        };
    }

    bool write_credential(std::string_view) override { return false; }
    void reset() noexcept override { ++resetCount; }

    std::string loadedPeer;
    std::size_t resetCount = 0;

private:
    std::array<std::uint8_t, 32> secret = filled<32>(6);
    std::array<std::uint8_t, 32> localChallenge{};
};

class FakeReceiverAuthenticator final : public ReceiverAuthenticator {
public:
    CredentialState load_credential(std::string_view peerId) override {
        activePeer = peerId;
        return peerId == "source" ? CredentialState::present : CredentialState::unavailable;
    }

    bool approve_enrollment(std::string_view, std::string_view) override { return false; }

    std::optional<AuthChallenge> prepare_enrollment(
        std::string_view, std::span<const std::uint8_t>
    ) override {
        return std::nullopt;
    }

    std::optional<AuthChallenge> generate_challenge(std::string_view peerId) override {
        if (peerId != "source") return std::nullopt;
        responderChallenge = filled<32>(1);
        return AuthChallenge{.nonce = responderChallenge};
    }

    bool verify_peer(
        std::string_view peerId,
        std::span<const std::uint8_t> nonce,
        std::span<const std::uint8_t> proof
    ) override {
        verified = peerId == "source" && nonce.size() == 32 && proof.size() == 32
            && RustAuthV1::verify_proof(proof, secret, peerId, "receiver", nonce)
                == RustAuthV1Status::success;
        return verified;
    }

    std::optional<std::array<std::uint8_t, SC_AUTH_PROOF_BYTES>> create_mutual_proof(
        std::string_view peerId,
        std::span<const std::uint8_t> peerNonce
    ) override {
        if (!verified || peerId != "source" || peerNonce.size() != 32) return std::nullopt;
        initiatorChallenge.assign(peerNonce.begin(), peerNonce.end());
        const auto proof = RustAuthV1::create_proof(
            secret, "receiver", peerId, peerNonce);
        return proof ? std::optional(proof.bytes) : std::nullopt;
    }

    std::optional<RustSecureRecordMaterial> record_material(
        std::string_view peerId
    ) override {
        if (!verified || peerId != "source" || initiatorChallenge.size() != 32) {
            return std::nullopt;
        }
        RustSecureRecordMaterial output{
            .pairSecret = secret,
            .responderChallenge = responderChallenge,
            .initiatorChallenge = {},
        };
        std::copy(initiatorChallenge.begin(), initiatorChallenge.end(),
                  output.initiatorChallenge.begin());
        return output;
    }

    bool write_credential(std::string_view) override { return false; }
    void reset() noexcept override { ++resetCount; }

    std::string activePeer;
    std::size_t resetCount = 0;
    bool verified = false;

private:
    std::array<std::uint8_t, 32> secret = filled<32>(6);
    std::array<std::uint8_t, 32> responderChallenge{};
    std::vector<std::uint8_t> initiatorChallenge;
};

struct Bridge {
    struct SourceWrite {
        std::vector<std::uint8_t> bytes;
        SourceSessionCallbacks::WriteCompletion completion;
    };

    SourceSession* source = nullptr;
    ReceiverSession* receiver = nullptr;
    std::deque<SourceWrite> toReceiver;
    std::deque<std::vector<std::uint8_t>> toSource;
    std::mutex admissionMutex;
    std::function<void()> beforeProgressAdmission;
    std::optional<SourceSessionCallbacks::WriteCompletion> heldSourceCompletion;
    bool holdNextSourceCompletion = false;
    std::uint64_t openOperation = 0;
    std::uint64_t timerToken = 0;
    std::vector<SourceHandshakeStage> stages;
    std::size_t receiverReady = 0;
    std::size_t sourceReady = 0;
    std::size_t sourceStreaming = 0;
    std::size_t receiverVideo = 0;
    std::optional<VideoConfig> lastVideoConfig;
    std::optional<SourceCapabilityBinding> sourceBinding;
    std::optional<ScReceiverProgressWireV1> receivedProgress;
    std::vector<ReceiverCapabilityBinding> receiverBindings;
    std::vector<std::uint64_t> receivedSourceFrameIds;
    std::vector<std::uint64_t> receivedStreamEpochs;
    std::vector<std::uint32_t> keyframeReasons;
    std::size_t closeRequests = 0;
    std::vector<std::string> trace;

    static std::string source_state(SourceSessionState state) {
        switch (state) {
        case SourceSessionState::idle: return "idle";
        case SourceSessionState::connecting: return "connecting";
        case SourceSessionState::authenticating: return "authenticating";
        case SourceSessionState::negotiating: return "negotiating";
        case SourceSessionState::ready: return "ready";
        case SourceSessionState::streaming: return "streaming";
        case SourceSessionState::closing: return "closing";
        case SourceSessionState::closed: return "closed";
        case SourceSessionState::failed: return "failed";
        }
        return "unknown";
    }

    static std::string receiver_state(ReceiverSessionState state) {
        switch (state) {
        case ReceiverSessionState::waitingHello: return "waitingHello";
        case ReceiverSessionState::authenticating: return "authenticating";
        case ReceiverSessionState::ready: return "ready";
        case ReceiverSessionState::closed: return "closed";
        case ReceiverSessionState::failed: return "failed";
        }
        return "unknown";
    }

    void add_trace(std::string value) { trace.push_back(std::move(value)); }

    void dump_trace() const {
        for (const auto& value : trace) std::cerr << "TRACE: " << value << '\n';
    }

    void snapshot_trace(std::string_view label) {
        std::string line(label);
        if (source) {
            ScSecureConnectionSnapshotV1 snapshot{};
            if (source->snapshot(snapshot)) {
                line += " src=" + source_state(source->state())
                    + " phase=" + std::to_string(snapshot.session_phase)
                    + " record=" + std::to_string(snapshot.record_phase)
                    + " active=" + std::to_string(snapshot.records_active)
                    + " effects=" + std::to_string(snapshot.pending_effect_count);
            } else {
                line += " src=" + source_state(source->state()) + " snapshot=closed";
            }
        }
        if (receiver) {
            line += " recv=" + receiver_state(receiver->state())
                + " records=" + std::to_string(receiver->records_active());
        }
        add_trace(std::move(line));
    }

    SourceSessionCallbacks source_callbacks() {
        return {
            .openTransport = [this](std::uint64_t operation) {
                openOperation = operation;
                add_trace("source open op=" + std::to_string(operation));
                return operation != 0;
            },
            .write = [this](std::vector<std::uint8_t> bytes,
                            SourceSessionCallbacks::WriteCompletion completion) {
                if (holdNextSourceCompletion) {
                    holdNextSourceCompletion = false;
                    heldSourceCompletion = std::move(completion);
                    toReceiver.push_back({std::move(bytes), {}});
                    add_trace("queue source->receiver held completion");
                } else {
                    toReceiver.push_back({std::move(bytes), std::move(completion)});
                    add_trace("queue source->receiver completion");
                }
                return true;
            },
            .armHandshakeTimer = [this](std::uint64_t token) {
                if (timerToken != 0 || token == 0) return false;
                timerToken = token;
                stages.clear();
                return true;
            },
            .cancelHandshakeTimer = [this](std::uint64_t token) {
                if (timerToken == token) timerToken = 0;
            },
            .advanceHandshakeTimer = [this](std::uint64_t token, SourceHandshakeStage stage) {
                if (token == 0 || token != timerToken) return false;
                stages.push_back(stage);
                return true;
            },
            .onState = [this](SourceSessionState state) {
                add_trace("source state=" + source_state(state));
            },
            .onReady = [this] { ++sourceReady; },
            .onStreaming = [this] { ++sourceStreaming; },
            .onCloseTransport = [this] { ++closeRequests; },
            .onRequestKeyframe = [this](std::uint32_t reason) {
                keyframeReasons.push_back(reason);
            },
            .onReceiverProgress = [this](const ScReceiverProgressWireV1& progress) {
                receivedProgress = progress;
            },
            .onLog = [this](std::string value) { add_trace("source log=" + value); },
            .onCapabilityBinding = [this](const SourceCapabilityBinding& binding) {
                sourceBinding = binding;
                add_trace("source binding input=" + std::to_string(binding.inputPolicy));
                return true;
            },
        };
    }

    ReceiverSessionCallbacks receiver_callbacks() {
        return {
            .send = [this](std::vector<std::uint8_t> bytes, bool) {
                std::scoped_lock lock(admissionMutex);
                toSource.push_back(std::move(bytes));
                add_trace("queue receiver->source");
                return true;
            },
            .sendReceiverProgress = [this](std::vector<std::uint8_t> bytes) {
                if (beforeProgressAdmission) beforeProgressAdmission();
                std::scoped_lock lock(admissionMutex);
                toSource.push_back(std::move(bytes));
                add_trace("queue receiver progress");
                return true;
            },
            .sendFinalAckAndWait = [this](std::vector<std::uint8_t> bytes,
                                          std::uint64_t operation,
                                          std::uint64_t generation) {
                if (operation == 0 || generation == 0) return false;
                toSource.push_back(std::move(bytes));
                add_trace("queue receiver final ack op=" + std::to_string(operation));
                return true;
            },
            .onVideoConfig = [this](const VideoConfig& config) { lastVideoConfig = config; },
            .onVideoFrame = [this](const ReceivedVideoAccessUnitView& frame) {
                ++receiverVideo;
                require(frame.metadataPresent && frame.keyframe,
                        "receiver sees canonical source video metadata");
                require(frame.payload.size() == 5 && frame.payload[4] == 0x65,
                        "receiver sees the Annex-B access unit after metadata");
                receivedSourceFrameIds.push_back(frame.sourceFrameId);
                receivedStreamEpochs.push_back(frame.streamEpoch);
            },
            .onRecoveryAnchor = [](const ReceiverMediaRecoveryIdentity&) {
                return ReceiverMediaRecoveryArmResult::rejected;
            },
            .onState = [this](ReceiverSessionState state) {
                add_trace("receiver state=" + receiver_state(state));
            },
            .onReady = [this] { ++receiverReady; },
            .onLog = [this](std::string value) { add_trace("receiver log=" + value); },
            .onPairingPrompt = [] { return true; },
            .onAuthenticationReady = [] { return std::optional<std::uint64_t>{77}; },
            .onReleaseAdmission = [](std::uint64_t) {},
            .onCloseTransport = [] {},
            .onCapabilityBinding = [this](const ReceiverCapabilityBinding& binding) {
                receiverBindings.push_back(binding);
                add_trace("receiver binding intent=" + std::to_string(binding.intentV2)
                    + " input=" + std::to_string(static_cast<std::uint8_t>(binding.inputPolicy)));
                return binding.intentV2
                    && binding.projection == CapabilityProjection::mirror
                    && binding.inputPolicy
                        == capability_intent_v2_wire::CapabilityIntentV2InputPolicy::view_only;
            },
            .onEnrollmentDecision = [](bool) {},
            .onArmHandshakeTimer = [](ReceiverSessionTimerContext context) {
                return context.generation != 0 && context.token != 0;
            },
            .onCancelHandshakeTimer = [](ReceiverSessionTimerContext) {},
        };
    }

    void pump() {
        while (!toReceiver.empty() || !toSource.empty()) {
            if (!toReceiver.empty()) {
                auto write = std::move(toReceiver.front());
                toReceiver.pop_front();
                snapshot_trace("deliver source->receiver");
                receiver->ingest(write.bytes);
                if (write.completion) {
                    add_trace("complete source write");
                    write.completion(true);
                }
            } else {
                auto bytes = std::move(toSource.front());
                toSource.pop_front();
                snapshot_trace("deliver receiver->source");
                source->ingest(bytes);
            }
        }
    }

    void complete_held(bool success) {
        require(heldSourceCompletion.has_value(), "held source completion exists");
        auto completion = std::move(*heldSourceCompletion);
        heldSourceCompletion.reset();
        completion(success);
    }
};

constexpr std::uint64_t kReceiverCapabilities =
    SC_CAPABILITY_BIT_MEDIA_RECEIVER
    | SC_CAPABILITY_BIT_PROJECTION_MIRROR
    | SC_CAPABILITY_BIT_TRANSPORT_TCP;

constexpr capability_intent_profile_v2_wire::CapabilityIntentProfileV2Axes kReceiverProfile{
    .local_role_bits = SC_COLLABORATION_INTENT_BIT_ROLE_SINK,
    .source_topology_bits = SC_COLLABORATION_INTENT_BIT_SOURCE_MIRROR,
    .sink_presentation_bits = SC_COLLABORATION_INTENT_BIT_SINK_WINDOWED,
    .input_policy_bits = SC_COLLABORATION_INTENT_BIT_INPUT_VIEW_ONLY,
    .transport_preference_bits = SC_COLLABORATION_INTENT_BIT_TRANSPORT_RELIABLE,
    .topology_bits = SC_COLLABORATION_INTENT_BIT_TOPOLOGY_DIRECT,
};

std::unique_ptr<ReceiverSession> make_receiver(
    Bridge& bridge,
    std::uint64_t generation,
    std::shared_ptr<FakeReceiverAuthenticator> authenticator
) {
    return std::make_unique<ReceiverSession>(
        "receiver", "Windows Receiver", ReceiverCaps{1920, 1080, 60, 1.0F}, false,
        generation, kReceiverCapabilities, kReceiverProfile,
        bridge.receiver_callbacks(), std::move(authenticator));
}

// Hold a normal progress sample between formation and FIFO admission while
// a second producer requests recovery on the same live, paired session.
void concurrent_feedback_and_keyframe(
    Bridge& bridge, ReceiverSession& receiver, ScReceiverProgressSnapshotV1 progress
) {
    using namespace std::chrono_literals;
    std::promise<void> entered, release, started;
    auto resume = release.get_future();
    bridge.beforeProgressAdmission = [&] {
        entered.set_value();
        require(resume.wait_for(5s) == std::future_status::ready, "progress release timed out");
    };
    progress.session_generation = 3;
    auto sample = std::async(std::launch::async, [&] {
        return receiver.publish_receiver_progress(2, 3, progress, false);
    });
    require(entered.get_future().wait_for(5s) == std::future_status::ready,
            "progress reached FIFO admission");
    auto keyframe = std::async(std::launch::async, [&] {
        started.set_value();
        return receiver.request_keyframe();
    });
    require(started.get_future().wait_for(5s) == std::future_status::ready,
            "keyframe producer started");
    require(keyframe.wait_for(100ms) == std::future_status::timeout,
            "keyframe admission cannot pass the earlier feedback admission");
    require(receiver.records_active(), "ABI snapshot remains available during FIFO admission");
    release.set_value();
    require(sample.get() == ReceiverProgressFeedbackResult::sent && keyframe.get(),
            "both producers admitted after release");
    bridge.beforeProgressAdmission = {};
    require(bridge.toSource.size() == 2 && bridge.trace.size() >= 2
                && bridge.trace[bridge.trace.size() - 2] == "queue receiver progress"
                && bridge.trace.back() == "queue receiver->source",
            "feedback entered the FIFO before the keyframe request");
    bridge.pump();
    require(bridge.receivedProgress && bridge.receivedProgress->decoder_generation == 3
                && bridge.keyframeReasons.size() == 2
                && bridge.source->state() == SourceSessionState::streaming,
            "the paired source accepted both ordered control messages");
}

void run_source_generation_pair() {
    Bridge bridge;
    auto sourceAuth1 = std::make_shared<FakeSourceAuthenticator>();
    SourceSession source1(
        "source", "Windows Source", SourceVideoConfig{1920, 1080, 60, 9001},
        sourceAuth1, bridge.source_callbacks(), 1);
    bridge.source = &source1;
    auto receiverAuth1 = std::make_shared<FakeReceiverAuthenticator>();
    auto receiver1 = make_receiver(bridge, 1, receiverAuth1);
    bridge.receiver = receiver1.get();

    source1.start();
    require(source1.state() == SourceSessionState::connecting && bridge.openOperation != 0,
            "source start opens a native transport operation");
    const std::array<std::uint8_t, 5> accessUnit{0, 0, 0, 1, 0x65};
    require(!source1.send_video(accessUnit, 1, 10, true),
            "source rejects capture before transport and Ready");
    source1.transport_opened(bridge.openOperation + 1);
    require(bridge.stages.empty(), "stale dial cannot extend the pairing timer");
    source1.transport_opened(bridge.openOperation);
    source1.transport_opened(bridge.openOperation);
    require(bridge.stages == std::vector{SourceHandshakeStage::awaitingPeer},
            "only the first matching dial starts the pairing window");
    bridge.pump();
    const std::vector expectedStages{
        SourceHandshakeStage::awaitingPeer, SourceHandshakeStage::authenticating};
    require(bridge.stages == expectedStages && bridge.timerToken == 0,
            "HELLO_ACK advances once and Ready cancels the original handshake timer");
    bridge.dump_trace();
    require(source1.state() == SourceSessionState::ready && source1.records_active()
                && source1.video_config_sent() && bridge.sourceReady == 1,
            "source reaches Ready only after canonical Record and video_config write");
    require(receiver1->state() == ReceiverSessionState::ready && bridge.receiverReady == 1,
            "paired production ReceiverSession reaches Ready");
    require(bridge.sourceBinding && bridge.sourceBinding->negotiated
                && bridge.sourceBinding->inputPolicy
                    == SC_COLLABORATION_INTENT_INPUT_VIEW_ONLY
                && bridge.receiverBindings.size() == 1,
            "source and receiver commit the exact VIEW_ONLY intent");
    require(bridge.lastVideoConfig && bridge.lastVideoConfig->lowLatency,
            "receiver consumed the canonical video_config");

    bridge.holdNextSourceCompletion = true;
    require(source1.send_video(accessUnit, 1, 10, true),
            "source accepts Annex-B only after Ready and config completion");
    bridge.pump();
    require(bridge.receiverVideo == 1 && source1.state() == SourceSessionState::ready
                && bridge.sourceStreaming == 0,
            "streaming fact waits for actual source writer completion");

    source1.stop();
    require(source1.state() == SourceSessionState::closing && bridge.closeRequests == 1,
            "source stop requests transport teardown through the owner callback");
    source1.transport_closed();
    require(source1.state() == SourceSessionState::closed,
            "source transport closure settles the fixed generation");

    auto sourceAuth2 = std::make_shared<FakeSourceAuthenticator>();
    SourceSession source2(
        "source", "Windows Source", SourceVideoConfig{1920, 1080, 60, 9002},
        sourceAuth2, bridge.source_callbacks(), 2);
    bridge.source = &source2;
    auto receiverAuth2 = std::make_shared<FakeReceiverAuthenticator>();
    auto receiver2 = make_receiver(bridge, 2, receiverAuth2);
    bridge.receiver = receiver2.get();
    source2.start();
    source2.transport_opened(bridge.openOperation);
    bridge.pump();
    require(bridge.stages == expectedStages && bridge.timerToken == 0,
            "reconnecting uses a new bounded handshake");
    require(source2.state() == SourceSessionState::ready && source2.generation() == 2
                && source2.video_config_sent(),
            "a fresh SourceSession starts with the next runtime generation");

    bridge.complete_held(true);
    require(source1.state() == SourceSessionState::closed
                && source2.state() == SourceSessionState::ready
                && bridge.sourceStreaming == 0,
            "generation-one completion cannot advance generation-two SourceSession");

    const std::array<std::uint8_t, 5> secondAccessUnit{0, 0, 0, 1, 0x65};
    require(source2.send_video(secondAccessUnit, 2, 20, true),
            "generation-two source sends an IDR with immediate writer completion");
    bridge.pump();
    require(source2.state() == SourceSessionState::streaming
                && bridge.sourceStreaming == 1 && bridge.receiverVideo == 2
                && bridge.receivedSourceFrameIds == std::vector<std::uint64_t>{1, 2}
                && bridge.receivedStreamEpochs == std::vector<std::uint64_t>{9001, 9002},
            "generation-two writer completion advances Source streaming exactly once");

    ScReceiverProgressSnapshotV1 progress{};
    progress.struct_size = sizeof(progress);
    progress.api_version = SC_API_VERSION_V1;
    progress.phase = SC_RECEIVER_PROGRESS_PHASE_ACTIVE;
    progress.session_generation = 2;
    progress.stage_counts[0] = 3;
    progress.stage_counts[1] = 2;
    progress.stage_counts[2] = 2;
    progress.stage_counts[3] = 1;
    progress.latest_source_frame_ids[0] = 2;
    progress.latest_source_frame_ids[1] = 2;
    progress.latest_source_frame_ids[2] = 2;
    progress.latest_source_frame_ids[3] = 2;
    require(
        receiver2->publish_receiver_progress(2, 2, progress, false)
            == ReceiverProgressFeedbackResult::sent,
        "paired ReceiverSession publishes a valid active progress snapshot");
    bridge.pump();
    require(
        bridge.receivedProgress
            && bridge.receivedProgress->session_generation == 2
            && bridge.receivedProgress->decoder_generation == 2
            && bridge.receivedProgress->stage_counts[0] == 3
            && bridge.receivedProgress->latest_source_frame_ids[0] == 2
            && source2.state() == SourceSessionState::streaming,
        "Source decodes typed receiver progress without leaving streaming");

    require(receiver2->request_keyframe(),
            "paired ReceiverSession emits the canonical reliable keyframe request");
    bridge.pump();
    require(bridge.keyframeReasons == std::vector<std::uint32_t>{
                SC_KEYFRAME_REQUEST_REASON_UNSPECIFIED},
            "source receives the exact canonical keyframe request reason");

    concurrent_feedback_and_keyframe(bridge, *receiver2, progress);

    ScSessionControlWireV1 plaintextControl{};
    plaintextControl.struct_size = sizeof(plaintextControl);
    plaintextControl.api_version = SC_API_VERSION_V1;
    plaintextControl.kind = SC_SESSION_CONTROL_KIND_PING_V1;
    plaintextControl.sequence = 1;
    std::size_t controlBytes = 0;
    require(sc_session_control_wire_encode_v1(
                &plaintextControl, nullptr, 0, &controlBytes) == SC_BUFFER_TOO_SMALL,
            "plaintext control size query");
    std::vector<std::uint8_t> controlPayload(controlBytes);
    require(sc_session_control_wire_encode_v1(
                &plaintextControl, controlPayload.data(), controlPayload.size(), &controlBytes)
                == SC_OK,
            "plaintext control canonical encode");
    const auto plaintextFrame = encode_frame(Channel::control, 0, controlPayload);
    source2.ingest(plaintextFrame);
    require(source2.state() == SourceSessionState::failed,
            "post-auth plaintext CONTROL is rejected by canonical secure Core");
}

}  // namespace

int main() {
    run_source_generation_pair();
    std::cout << "ok: Windows SourceSession uses canonical Auth/Record/VIEW_ONLY and generation fencing\n";
    return 0;
}
