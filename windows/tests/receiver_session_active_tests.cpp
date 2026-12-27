#include "core/control_json.hpp"
#include "win/windows_receiver_server.hpp"
#include "core/receiver_session.hpp"
#include "core/rust_capability.hpp"
#include "core/rust_receiver_presentation.hpp"
#include "media/receiver_progress_driver.hpp"
#include "superconnect_media_recovery.h"
#include "superconnect_video_meta.h"
#include "superconnect_session.h"

#include <algorithm>
#include <array>
#include <chrono>
#include <cstdlib>
#include <future>
#include <iostream>
#include <memory>
#include <optional>
#include <span>
#include <string>
#include <string_view>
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

std::vector<std::uint8_t> control(std::string_view json) {
    return encode_frame(Channel::control, 0, std::span(
        reinterpret_cast<const std::uint8_t*>(json.data()), json.size()
    ));
}

std::vector<std::uint8_t> recovery_anchor_control(
    std::uint64_t streamGeneration,
    std::uint64_t recoveryId,
    std::uint64_t sourceFrameId
) {
    ScMediaRecoveryWireV1 value{};
    value.struct_size = sizeof(value);
    value.api_version = SC_API_VERSION_V1;
    value.message_type = SC_MEDIA_RECOVERY_WIRE_ANCHOR;
    value.generation = streamGeneration;
    value.recovery_id = recoveryId;
    value.source_frame_id = sourceFrameId;
    std::size_t needed = 0;
    require(sc_media_recovery_wire_encode_v1(&value, nullptr, 0, &needed)
                == SC_BUFFER_TOO_SMALL && needed > 0,
            "recovery anchor size query");
    std::vector<std::uint8_t> wire(needed);
    const auto capacity = needed;
    require(sc_media_recovery_wire_encode_v1(
                &value, wire.data(), wire.size(), &needed) == SC_OK
                && needed == capacity,
            "recovery anchor canonical encode");
    return encode_frame(Channel::control, 0, wire);
}

void set_hello_text(ScSessionHelloTextV1& output, std::string_view value) {
    require(!value.empty() && value.size() <= std::size(output.bytes), "hello text bound");
    output.length = static_cast<std::uint32_t>(value.size());
    std::copy(value.begin(), value.end(), output.bytes);
}

std::vector<std::uint8_t> hello_control(
    std::optional<std::uint16_t> capability = std::nullopt,
    std::optional<std::uint16_t> intent = std::nullopt,
    std::uint32_t projection = 0
) {
    ScSessionHelloWireV1 value{};
    value.struct_size = sizeof(value); value.api_version = SC_API_VERSION_V1;
    value.kind = SC_SESSION_HELLO_KIND_HELLO_V1;
    value.supported_roles = SC_SESSION_HELLO_ROLE_SOURCE_V1;
    value.presence = SC_SESSION_HELLO_FIELD_ENROLLMENT_KEY_V1;
    value.protocol_version = 2; value.auth_version = 1; value.record_version = 1;
    value.capability_version = capability.value_or(0);
    value.capability_intent_version = intent.value_or(0);
    value.desired_role = SC_SESSION_HELLO_ROLE_SOURCE_V1;
    value.projection = projection;
    const auto key = filled<65>(7);
    std::copy(key.begin(), key.end(), value.enrollment_key);
    set_hello_text(value.legacy_role, "mac"); set_hello_text(value.peer_id, "mac-peer");
    set_hello_text(value.platform, "macos"); set_hello_text(value.device_name, "Mac");
    set_hello_text(value.pairing_token, "ble-nearby-token");
    std::size_t needed = 0;
    require(sc_session_hello_wire_encode_v1(&value, nullptr, 0, &needed)
                == SC_BUFFER_TOO_SMALL && needed > 0,
            "hello size query");
    std::vector<std::uint8_t> wire(needed); const auto capacity = needed;
    require(sc_session_hello_wire_encode_v1(
                &value, wire.data(), wire.size(), &needed) == SC_OK && needed == capacity,
            "hello canonical encode");
    return encode_frame(Channel::control, 0, wire);
}

std::string payload(const std::vector<std::uint8_t>& encoded) {
    const auto frames = FrameDecoder().push(encoded);
    require(frames.size() == 1, "outgoing CONTROL frame count");
    return {frames[0].payload.begin(), frames[0].payload.end()};
}

class FakeAuthenticator final : public ReceiverAuthenticator {
public:
    CredentialState load_credential(std::string_view peer) override {
        events.push_back("load");
        loadedPeer = peer;
        return enrollment ? CredentialState::missing : CredentialState::present;
    }

    bool approve_enrollment(std::string_view peer, std::string_view) override {
        events.push_back("approve");
        approved = peer == "mac-peer";
        return approved;
    }

    std::optional<AuthChallenge> prepare_enrollment(
        std::string_view peer,
        std::span<const std::uint8_t> peerKey
    ) override {
        events.push_back("prepare");
        if (!approved || peer != "mac-peer"
            || !std::ranges::equal(peerKey, filled<65>(7))) return std::nullopt;
        return AuthChallenge{
            .enrollment = true,
            .ephemeralPublicKey = filled<65>(9),
            .nonce = filled<SC_AUTH_NONCE_BYTES>(1),
            .encryptedSecret = filled<SC_AUTH_SEALED_SECRET_BYTES>(3),
            .salt = filled<SC_AUTH_PAIRING_SALT_BYTES>(4),
            .aeadNonce = filled<SC_AUTH_AEAD_NONCE_BYTES>(5),
        };
    }

    std::optional<AuthChallenge> generate_challenge(std::string_view peer) override {
        events.push_back("challenge");
        if (enrollment || peer != "mac-peer") return std::nullopt;
        return AuthChallenge{
            .nonce = filled<SC_AUTH_NONCE_BYTES>(1),
        };
    }

    bool verify_peer(
        std::string_view peer,
        std::span<const std::uint8_t> nonce,
        std::span<const std::uint8_t> proof
    ) override {
        events.push_back("verify");
        verified = peer == "mac-peer"
            && std::ranges::equal(nonce, filled<SC_AUTH_NONCE_BYTES>(1))
            && std::ranges::equal(proof, filled<SC_AUTH_PROOF_BYTES>(0));
        return verified;
    }

    std::optional<std::array<std::uint8_t, SC_AUTH_PROOF_BYTES>> create_mutual_proof(
        std::string_view peer,
        std::span<const std::uint8_t> nonce
    ) override {
        events.push_back("mutual");
        return verified && peer == "mac-peer"
                && std::ranges::equal(nonce, filled<SC_AUTH_NONCE_BYTES>(1))
            ? std::optional(filled<SC_AUTH_PROOF_BYTES>(2)) : std::nullopt;
    }

    std::optional<RustSecureRecordMaterial> record_material(
        std::string_view peer
    ) override {
        if (!verified || peer != "mac-peer") return std::nullopt;
        return RustSecureRecordMaterial{
            .pairSecret = filled<32>(6),
            .responderChallenge = filled<32>(1),
            .initiatorChallenge = filled<32>(1),
        };
    }

    bool write_credential(std::string_view peer) override {
        events.push_back("write");
        persisted = enrollment && verified && peer == "mac-peer";
        return persisted;
    }

    void reset() noexcept override { ++resetCount; }

    std::vector<std::string> events;
    std::string loadedPeer;
    bool enrollment = false;
    bool approved = false;
    bool verified = false;
    bool persisted = false;
    std::size_t resetCount = 0;
};

struct Harness {
    std::vector<std::vector<std::uint8_t>> sent;
    std::vector<std::vector<std::uint8_t>> progressSent;
    std::vector<bool> replaceable;
    std::vector<std::string> order;
    std::vector<std::uint64_t> releases;
    std::size_t ready = 0;
    std::size_t pairing = 0;
    std::size_t video = 0;
    std::vector<std::uint8_t> lastVideo;
    std::uint64_t lastSourceFrameId = 0;
    std::uint64_t lastStreamEpoch = 0;
    bool lastKeyframe = false;
    std::vector<ReceiverMediaRecoveryIdentity> recoveryAnchors;
    std::function<ReceiverMediaRecoveryArmResult(
        const ReceiverMediaRecoveryIdentity&
    )> armRecovery;
    std::optional<VideoConfig> lastVideoConfig;
    bool allowClaim = true;
    bool allowFinalAckWrite = true;
    bool applyBinding = true;
    bool allowProgressSend = true;
    std::vector<ReceiverCapabilityBinding> bindings;
    std::vector<bool> enrollmentDecisions;
    std::vector<ReceiverSessionTimerContext> armedTimers;
    std::vector<ReceiverSessionTimerContext> cancelledTimers;
    std::optional<ReceiverSessionTimerContext> activeTimer;
    std::size_t transportCloses = 0;
    std::vector<std::pair<std::uint64_t, std::uint64_t>> finalAckCompletions;

    ReceiverSessionCallbacks callbacks() {
        return {
            .send = [this](std::vector<std::uint8_t> bytes, bool canReplace) {
                if (!canReplace) {
                    const auto json = payload(bytes);
                    if (const auto type = control_json::string(json, "type")) {
                        order.push_back(*type);
                    }
                }
                sent.push_back(std::move(bytes));
                replaceable.push_back(canReplace);
                return true;
            },
            .sendReceiverProgress = [this](std::vector<std::uint8_t> bytes) {
                if (!allowProgressSend) return false;
                progressSent.push_back(std::move(bytes));
                return true;
            },
            .sendFinalAckAndWait = [this](
                std::vector<std::uint8_t> bytes,
                std::uint64_t operation,
                std::uint64_t generation
            ) {
                const auto json = payload(bytes);
                if (const auto type = control_json::string(json, "type")) {
                    order.push_back(*type);
                }
                sent.push_back(std::move(bytes));
                replaceable.push_back(false);
                finalAckCompletions.emplace_back(operation, generation);
                return allowFinalAckWrite;
            },
            .onVideoConfig = [this](const VideoConfig& config) { lastVideoConfig = config; },
            .onVideoFrame = [this](const ReceivedVideoAccessUnitView& accessUnit) {
                ++video;
                lastVideo.assign(accessUnit.payload.begin(), accessUnit.payload.end());
                lastSourceFrameId = accessUnit.sourceFrameId;
                lastStreamEpoch = accessUnit.streamEpoch;
                lastKeyframe = accessUnit.keyframe;
            },
            .onRecoveryAnchor = [this](const ReceiverMediaRecoveryIdentity& identity) {
                recoveryAnchors.push_back(identity);
                return armRecovery ? armRecovery(identity)
                                   : ReceiverMediaRecoveryArmResult::armed;
            },
            .onState = {},
            .onReady = [this] {
                ++ready;
                order.push_back("ready");
            },
            .onLog = {},
            .onPairingPrompt = [this] {
                ++pairing;
                order.push_back("pairing");
                return true;
            },
            .onAuthenticationReady = [this] {
                order.push_back("claim");
                return allowClaim ? std::optional<std::uint64_t>{77} : std::nullopt;
            },
            .onReleaseAdmission = [this](std::uint64_t claim) { releases.push_back(claim); },
            .onCloseTransport = [this] { ++transportCloses; },
            .onCapabilityBinding = [this](const ReceiverCapabilityBinding& binding) {
                order.push_back("binding");
                bindings.push_back(binding);
                return applyBinding;
            },
            .onEnrollmentDecision = [this](bool approved) {
                enrollmentDecisions.push_back(approved);
            },
            .onArmHandshakeTimer = [this](ReceiverSessionTimerContext context) {
                if (activeTimer || context.generation == 0 || context.token == 0) return false;
                armedTimers.push_back(context);
                activeTimer = context;
                return true;
            },
            .onCancelHandshakeTimer = [this](ReceiverSessionTimerContext context) {
                cancelledTimers.push_back(context);
                if (activeTimer == context) activeTimer.reset();
            },
        };
    }

    void fire(ReceiverSession& session, ReceiverSessionTimerContext context) {
        if (activeTimer == context) activeTimer.reset();
        session.handshake_timer_fired(context);
    }
};

std::vector<std::uint8_t> video_with_meta(
    std::span<const std::uint8_t> accessUnit,
    std::uint32_t sourceFrameId,
    std::uint64_t streamEpoch,
    bool keyframe
) {
    ScVideoMetaV1 meta{};
    meta.struct_size = sizeof(meta);
    meta.api_version = SC_API_VERSION_V1;
    meta.wire_version = 2;
    meta.is_keyframe = keyframe ? 1U : 0U;
    meta.source_frame_id = sourceFrameId;
    meta.capture_time_ms = 20;
    meta.access_unit_seq = sourceFrameId;
    meta.stream_epoch = streamEpoch;
    std::size_t needed = 0;
    require(sc_video_meta_encode_v1(&meta, nullptr, 0, &needed) == SC_BUFFER_TOO_SMALL,
            "video meta size query");
    std::vector<std::uint8_t> output(needed + accessUnit.size());
    require(sc_video_meta_encode_v1(&meta, output.data(), needed, &needed) == SC_OK,
            "video meta encode");
    std::copy(accessUnit.begin(), accessUnit.end(), output.begin() + needed);
    return output;
}

constexpr std::uint64_t kAllReceiverCapabilities =
    SC_CAPABILITY_BIT_MEDIA_RECEIVER
    | SC_CAPABILITY_BIT_PROJECTION_EXTEND
    | SC_CAPABILITY_BIT_PROJECTION_MIRROR
    | SC_CAPABILITY_BIT_PROJECTION_PRIMARY
    | SC_CAPABILITY_BIT_TRANSPORT_TCP;

constexpr capability_intent_profile_v2_wire::CapabilityIntentProfileV2Axes
kAllIntentProductProfile{
    .local_role_bits = SC_COLLABORATION_INTENT_BIT_ROLE_SINK,
    .source_topology_bits = SC_COLLABORATION_INTENT_BIT_SOURCE_EXTEND
        | SC_COLLABORATION_INTENT_BIT_SOURCE_MIRROR
        | SC_COLLABORATION_INTENT_BIT_SOURCE_PRIMARY
        | SC_COLLABORATION_INTENT_BIT_SOURCE_APPLICATION,
    .sink_presentation_bits = SC_COLLABORATION_INTENT_BIT_SINK_WINDOWED
        | SC_COLLABORATION_INTENT_BIT_SINK_FULLSCREEN
        | SC_COLLABORATION_INTENT_BIT_SINK_PICTURE_IN_PICTURE,
    .input_policy_bits = SC_COLLABORATION_INTENT_BIT_INPUT_VIEW_ONLY
        | SC_COLLABORATION_INTENT_BIT_INPUT_REMOTE_CONTROL
        | SC_COLLABORATION_INTENT_BIT_INPUT_REQUEST_CONTROL,
    .transport_preference_bits = SC_COLLABORATION_INTENT_BIT_TRANSPORT_RELIABLE
        | SC_COLLABORATION_INTENT_BIT_TRANSPORT_LOWEST_LATENCY
        | SC_COLLABORATION_INTENT_BIT_TRANSPORT_AUTOMATIC,
    .topology_bits = SC_COLLABORATION_INTENT_BIT_TOPOLOGY_DIRECT
        | SC_COLLABORATION_INTENT_BIT_TOPOLOGY_LOCAL_MULTI_PEER
        | SC_COLLABORATION_INTENT_BIT_TOPOLOGY_RELAYED,
};

constexpr std::string_view kAuth =
    R"({"type":"auth","proof":"AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=","macNonce":"AQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQE="})";

void trusted_local_path() {
    Harness harness;
    ReceiverSession session(
        "windows-peer", "Windows Desk", {2560, 1440, 120, 1.5F}, true, 11,
        kAllReceiverCapabilities, kAllIntentProductProfile,
        harness.callbacks()
    );
    require(harness.activeTimer.has_value()
                && harness.activeTimer->generation == 11
                && harness.activeTimer->token != 0,
            "Session start arms an owned generation/token timer");
    const auto cancelledTimer = *harness.activeTimer;
    session.ingest(hello_control());
    require(session.state() == ReceiverSessionState::ready, "trusted local reaches ready");
    require(!harness.activeTimer.has_value()
                && harness.cancelledTimers == std::vector{cancelledTimer},
            "Ready cancels the exact Session timer");
    harness.fire(session, cancelledTimer);
    require(session.state() == ReceiverSessionState::ready && harness.ready == 1,
            "a late callback after timer cancellation is inert");
    require(harness.order.size() >= 4 && harness.order[0] == "claim"
                && harness.order[1] == "hello_ack" && harness.order[2] == "binding"
                && harness.order[3] == "ready",
            "claim and legacy capability binding precede ready");
    require(harness.bindings.size() == 1
                && harness.bindings[0].projection == CapabilityProjection::extend
                && !harness.bindings[0].negotiated,
            "legacy peer keeps the frozen extend binding");
    require(harness.ready == 1, "ready callback is emitted once");

    session.ingest(control(R"({"type":"video_config","codec":"h264","width":2560,"height":1440,"hdr":"off","lowLatency":true,"refreshRate":120})"));
    require(harness.lastVideoConfig && harness.lastVideoConfig->width == 2560
                && harness.lastVideoConfig->height == 1440
                && harness.lastVideoConfig->refreshRate == 120
                && harness.lastVideoConfig->lowLatency,
            "canonical Rust video_config reaches the Windows platform callback");

    const std::vector<std::uint8_t> video{0, 0, 0, 1, 0x65};
    session.ingest(encode_frame(Channel::video, 1, video));
    session.ingest(encode_frame(Channel::video, 0, video));
    require(harness.video == 2 && harness.ready == 1,
            "streaming starts once while all ready video reaches the pipeline");

    const auto metadataVideo = video_with_meta(video, 77, 9001, true);
    session.ingest(encode_frame(Channel::video, 0, metadataVideo));
    require(harness.video == 3 && harness.lastVideo == video
                && harness.lastSourceFrameId == 77
                && harness.lastStreamEpoch == 9001 && harness.lastKeyframe,
            "complete v2 metadata is validated and stripped before media delivery");
    const std::vector<std::uint8_t> malformedMeta{0x53, 0x4D, 99, 0, 0, 0};
    session.ingest(encode_frame(Channel::video, 1, malformedMeta));
    require(harness.video == 3,
            "SM magic with malformed metadata cannot fall back to Annex-B");

    ScReceiverProgressSnapshotV1 progress{};
    progress.api_version = SC_API_VERSION_V1;
    progress.struct_size = sizeof(progress);
    progress.phase = SC_RECEIVER_PROGRESS_PHASE_ACTIVE;
    progress.session_generation = 1;
    progress.stage_counts[0] = 3;
    progress.stage_counts[1] = 2;
    progress.stage_counts[2] = 2;
    progress.stage_counts[3] = 1;
    progress.latest_source_frame_ids[0] = 77;
    progress.latest_source_frame_ids[1] = 77;
    progress.latest_source_frame_ids[2] = 77;
    progress.latest_source_frame_ids[3] = 77;
    require(session.publish_receiver_progress(11, 1, progress, false)
                == ReceiverProgressFeedbackResult::sent
                && harness.progressSent.size() == 1
                && control_json::string(payload(harness.progressSent.front()), "type")
                    == "receiver_progress",
            "streaming session frames the typed snapshot on reliable CONTROL");
    require(session.publish_receiver_progress(10, 1, progress, false)
                == ReceiverProgressFeedbackResult::staleGeneration,
            "session owner rejects a stale feedback generation");
    harness.allowProgressSend = false;
    progress.session_generation = 2;
    require(session.publish_receiver_progress(11, 2, progress, true)
                == ReceiverProgressFeedbackResult::sendFailed
                && session.state() == ReceiverSessionState::ready,
            "diagnostic send failure cannot fail or block the streaming session");

    InputEvent input;
    input.type = InputType::hover;
    input.tool = InputTool::mouse;
    require(session.send_input(input) && harness.replaceable.back(),
            "ready movement uses the replaceable input path");
    const auto sentInputCount = harness.sent.size();
    input.tool = static_cast<InputTool>(0xff);
    require(!session.send_input(input) && harness.sent.size() == sentInputCount,
            "invalid canonical INPUT fails closed before transport");
    require(session.send_input_reset("right_alt")
                && payload(harness.sent.back())
                    == R"({"type":"input_reset","reason":"right_alt"})"
                && !harness.replaceable.back(),
            "ready input reset uses the exact canonical Rust CONTROL bytes");
    require(session.request_keyframe()
                && payload(harness.sent.back()) == R"({"type":"request_keyframe"})"
                && !harness.replaceable.back(),
            "ready keyframe request uses the exact canonical Rust CONTROL bytes");
    session.transport_closed();
    session.transport_closed();
    require(session.publish_receiver_progress(11, 2, progress, false)
                == ReceiverProgressFeedbackResult::inactive,
            "transport close disconnects the feedback owner");
    require(harness.releases == std::vector<std::uint64_t>{77},
            "active claim releases exactly once on duplicate transport close");
}

void final_completion_outside_admission_lock() {
    using namespace std::chrono_literals;
    Harness harness;
    auto callbacks = harness.callbacks();
    ReceiverSession* owner = nullptr;
    int waits = 0;
    auto checkFence = [&] {
        auto racingReset = std::async(std::launch::async, [&] {
            return owner->send_input_reset("right_alt");
        });
        require(racingReset.wait_for(5s) == std::future_status::ready && !racingReset.get(),
                "a waiting writer never blocks a late producer or permits its reset");
        ++waits;
    };
    auto ack = callbacks.sendFinalAckAndWait;
    callbacks.sendFinalAckAndWait = [&](auto bytes, auto operation, auto generation) {
        checkFence();
        return ack(std::move(bytes), operation, generation);
    };
    auto send = callbacks.send;
    callbacks.send = [&](auto bytes, bool replaceable) {
        if (control_json::string(payload(bytes), "type") == "bye") checkFence();
        return send(std::move(bytes), replaceable);
    };
    ReceiverSession session("windows-peer", "Windows Desk", {}, true, 111,
        kAllReceiverCapabilities, kAllIntentProductProfile, std::move(callbacks));
    owner = &session;
    session.ingest(hello_control());
    require(session.state() == ReceiverSessionState::ready && waits == 1,
            "final ACK completed before Ready without holding the output lock");
    int admissions = 0;
    auto admit = [&](std::vector<std::uint8_t> bytes) {
        ++admissions;
        return payload(bytes) == R"({"type":"input_reset","reason":"right_alt"})";
    };
    require(session.send_input_reset("right_alt", admit) && admissions == 1,
            "phone reset uses the exact synchronous admission callback");
    session.close();
    require(waits == 2 && !session.send_input_reset("right_alt", admit) && admissions == 1
                && !session.request_keyframe(),
            "BYE waited outside the lock and permanently closed outbound admission");
}

void final_ack_requires_real_writer_completion() {
    Harness harness;
    harness.allowFinalAckWrite = false;
    ReceiverSession session(
        "windows-peer", "Windows Desk", {}, true, 111,
        kAllReceiverCapabilities, kAllIntentProductProfile, harness.callbacks()
    );
    session.ingest(hello_control());
    require(session.state() == ReceiverSessionState::failed && harness.ready == 0,
            "failed final ACK completion cannot advance Ready");
    require(harness.finalAckCompletions.size() == 1
                && harness.finalAckCompletions.front().first != 0
                && harness.finalAckCompletions.front().second == 111,
            "final ACK completion is bound to operation and generation");
}

void known_secret_and_ordering() {
    Harness harness;
    auto auth = std::make_shared<FakeAuthenticator>();
    ReceiverSession session(
        "windows-peer", "Windows Desk", {}, false, 12, kAllReceiverCapabilities,
        kAllIntentProductProfile,
        harness.callbacks(), auth
    );
    session.ingest(control(kAuth));
    require(session.state() == ReceiverSessionState::waitingHello && harness.sent.empty(),
            "out-of-order auth is ignored");
    session.ingest(hello_control());
    require(session.state() == ReceiverSessionState::authenticating,
            "known secret waits for peer proof");
    require(control_json::string(payload(harness.sent.back()), "nonce")
                == "AQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQE=",
            "challenge is carried by hello_ack");
    session.ingest(control(kAuth));
    require(session.state() == ReceiverSessionState::ready && auth->verified
                && session.records_active(),
            "known secret proof reaches ready");
    const auto claim = std::find(harness.order.begin(), harness.order.end(), "claim");
    const auto ack = std::find(harness.order.begin(), harness.order.end(), "auth_ack");
    const auto ready = std::find(harness.order.begin(), harness.order.end(), "ready");
    require(claim < ack && ack < ready, "claim precedes auth_ack and ready");
    require(std::ranges::any_of(harness.sent, [](const auto& frame) {
                return payload(frame)
                    == R"({"type":"auth_ack","proof":"AgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgI="})";
            }),
            "auth_ack bytes are encoded by the canonical Rust codec");

    require(session.send_input_reset("right_alt"),
            "authenticated Windows receiver seals outbound CONTROL");
    const auto sealed = FrameDecoder().push(harness.sent.back());
    require(sealed.size() == 1
                && sealed.front().channel == static_cast<std::uint8_t>(Channel::control)
                && sealed.front().payload.size() > 4
                && std::ranges::equal(
                    std::span(sealed.front().payload).first(4),
                    std::span<const std::uint8_t>(reinterpret_cast<const std::uint8_t*>("SCR1"), 4))
                && std::search(
                    sealed.front().payload.begin(), sealed.front().payload.end(),
                    reinterpret_cast<const std::uint8_t*>("input_reset"),
                    reinterpret_cast<const std::uint8_t*>("input_reset") + 11)
                    == sealed.front().payload.end(),
            "post-auth CONTROL is an opaque SC-RECORD-v1 payload");

    const auto sent = harness.sent.size();
    const auto readyCount = harness.ready;
    session.ingest(control(kAuth));
    require(session.state() == ReceiverSessionState::failed && harness.sent.size() == sent
                && harness.ready == readyCount && harness.transportCloses == 1,
            "post-activation plaintext CONTROL is fatal and emits no downgrade response");
    session.ingest(control(kAuth));
    require(harness.sent.size() == sent && harness.ready == readyCount,
            "post-terminal plaintext is inert and bounded");
}

void enrollment_path(bool loopbackTcp = false) {
    Harness harness;
    auto auth = std::make_shared<FakeAuthenticator>();
    auth->enrollment = true;
    ReceiverSession session(
        "windows-peer", "Windows Desk", {}, windows_receiver_tcp_trusted_local(loopbackTcp), 13, kAllReceiverCapabilities,
        kAllIntentProductProfile,
        harness.callbacks(), auth
    );
    session.ingest(hello_control());
    require(harness.pairing == 1
                && harness.enrollmentDecisions == std::vector<bool>{true}
                && session.state() == ReceiverSessionState::authenticating,
            "TCP mutual initiator requires enrollment challenge, including loopback");
    require(harness.sent.size() == 2
                && control_json::string(payload(harness.sent[0]), "type") == "hello_ack"
                && payload(harness.sent[1])
                    == R"({"type":"pair_secret","encSecret":"AwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMD","salt":"BAQEBAQEBAQEBAQEBAQEBA==","aeadNonce":"BQUFBQUFBQUFBQUF"})",
            "enrollment messages retain their wire ordering");
    session.ingest(control(kAuth));
    require(session.state() == ReceiverSessionState::ready && auth->persisted
                && session.records_active(),
            "verified enrollment persists and reaches ready");
    const auto claim = std::find(harness.order.begin(), harness.order.end(), "claim");
    const auto ack = std::find(harness.order.begin(), harness.order.end(), "auth_ack");
    require(claim < ack, "enrollment claim precedes auth_ack");
    require(std::find(auth->events.begin(), auth->events.end(), "write")
                < std::find(auth->events.begin(), auth->events.end(), "mutual"),
            "credential write precedes mutual acknowledgement creation");
}

void fail_closed_paths() {
    Harness missing;
    ReceiverSession noAuth(
        "windows-peer", "Windows Desk", {}, false, 14, kAllReceiverCapabilities,
        kAllIntentProductProfile,
        missing.callbacks()
    );
    noAuth.ingest(hello_control());
    require(noAuth.state() == ReceiverSessionState::failed
                && control_json::string(payload(missing.sent.front()), "reason") == "auth_required",
            "LAN without an authenticator fails closed");

    Harness timeout;
    ReceiverSession idle(
        "windows-peer", "Windows Desk", {}, false, 15, kAllReceiverCapabilities,
        kAllIntentProductProfile,
        timeout.callbacks()
    );
    require(timeout.activeTimer.has_value(), "idle Session owns its handshake timer");
    const auto timer = *timeout.activeTimer;
    timeout.fire(idle, timer);
    timeout.fire(idle, timer);
    require(idle.state() == ReceiverSessionState::failed && timeout.sent.size() == 1
                && control_json::string(payload(timeout.sent.front()), "reason") == "auth_timeout",
            "current timer reaches terminal once");

    Harness denied;
    denied.allowClaim = false;
    ReceiverSession busy(
        "windows-peer", "Windows Desk", {}, true, 16, kAllReceiverCapabilities,
        kAllIntentProductProfile,
        denied.callbacks()
    );
    busy.ingest(hello_control());
    require(busy.state() == ReceiverSessionState::failed && denied.ready == 0
                && control_json::string(payload(denied.sent.front()), "reason") == "session_busy",
            "admission rejection emits no success acknowledgement");

    Harness role;
    ReceiverSession mismatch(
        "windows-peer", "Windows Desk", {}, true, 17, kAllReceiverCapabilities,
        kAllIntentProductProfile,
        role.callbacks()
    );
    mismatch.ingest(control(
        R"({"type":"hello","protocolVersion":2,"peerId":"mac-peer","desiredRole":"receiver"})"
    ));
    require(mismatch.state() == ReceiverSessionState::failed
                && control_json::string(payload(role.sent.front()), "reason")
                    == "protocol_error",
            "invalid hello role fails before session admission");
}

std::string capability_envelope(
    std::string_view kind,
    std::uint64_t generation,
    std::uint64_t capabilities,
    std::string_view projection
) {
    return "{\"type\":\"capability\",\"capabilityEnvelope\":{\"kind\":\""
        + std::string(kind) + "\",\"generation\":\"" + std::to_string(generation)
        + "\",\"version\":1,\"capabilities\":\"" + std::to_string(capabilities)
        + "\",\"offererRole\":\"host\",\"selectorRole\":\"receiver\""
          ",\"projection\":\"" + std::string(projection)
        + "\",\"transport\":\"tcp\"}}";
}

void typed_projection_path(CapabilityProjection expected, std::string_view wire, std::uint64_t bit) {
    Harness harness;
    constexpr std::uint64_t sessionGeneration = 21;
    constexpr std::uint64_t offerGeneration = 901;
    ReceiverSession session(
        "windows-peer", "Windows Desk", {}, true, sessionGeneration,
        kAllReceiverCapabilities, kAllIntentProductProfile, harness.callbacks()
    );
    const auto projection = expected == CapabilityProjection::mirror
        ? SC_SESSION_HELLO_PROJECTION_MIRROR_V1
        : SC_SESSION_HELLO_PROJECTION_PRIMARY_V1;
    session.ingest(hello_control(1, 1, projection));
    require(session.state() == ReceiverSessionState::authenticating && harness.ready == 0,
            "typed peer waits for the capability transaction");
    require(control_json::integer(payload(harness.sent.front()),
                                  "capabilityNegotiationVersion") == 1,
            "hello_ack advertises the frozen capability schema version");

    const auto offered = SC_CAPABILITY_BIT_MEDIA_HOST | bit | SC_CAPABILITY_BIT_TRANSPORT_TCP;
    session.ingest(control(capability_envelope("offer", offerGeneration, offered, wire)));
    require(control_json::string(payload(harness.sent.back()), "type") == "capability",
            "selector emits a capability envelope");
    const auto selection = control_json::object(payload(harness.sent.back()), "capabilityEnvelope");
    require(selection
                && control_json::string(*selection, "kind") == "selection"
                && control_json::string(*selection, "generation") == "901"
                && control_json::string(*selection, "capabilities") == "0"
                && control_json::string(*selection, "projection") == wire,
            "selection matches the shared decimal-string envelope exactly");

    session.ingest(control(capability_envelope("commit", offerGeneration, 0, wire)));
    require(session.state() == ReceiverSessionState::ready && harness.ready == 1
                && harness.bindings.size() == 1
                && harness.bindings[0].projection == expected
                && harness.bindings[0].negotiated,
            "typed exact projection commits before ready");
    const auto claim = std::find(harness.order.begin(), harness.order.end(), "claim");
    const auto ack = std::find(harness.order.begin(), harness.order.end(), "hello_ack");
    const auto selectionSent = std::find(harness.order.begin(), harness.order.end(), "capability");
    const auto bindingApplied = std::find(harness.order.begin(), harness.order.end(), "binding");
    const auto ready = std::find(harness.order.begin(), harness.order.end(), "ready");
    require(claim < ack && ack < selectionSent && selectionSent < bindingApplied
                && bindingApplied < ready,
            "admission, final ack, selection and binding precede ready in order");
    session.ingest(control(capability_envelope("commit", offerGeneration, 0, wire)));
    require(harness.ready == 1 && harness.bindings.size() == 1,
            "duplicate typed commit is idempotent end to end");
}

std::string intent_profile(
    std::uint64_t generation,
    std::string_view senderRole,
    std::uint64_t localRoleBits,
    std::uint64_t sourceTopologyBits,
    std::uint64_t sinkPresentationBits,
    std::uint64_t inputPolicyBits,
    std::uint64_t transportPreferenceBits,
    std::uint64_t topologyBits
) {
    return "{\"type\":\"capability_intent_profile_v2\",\"schemaVersion\":2,"
        "\"generation\":\"" + std::to_string(generation) + "\",\"senderRole\":\""
        + std::string(senderRole) + "\",\"localRoleBits\":\""
        + std::to_string(localRoleBits) + "\",\"sourceTopologyBits\":\""
        + std::to_string(sourceTopologyBits) + "\",\"sinkPresentationBits\":\""
        + std::to_string(sinkPresentationBits) + "\",\"inputPolicyBits\":\""
        + std::to_string(inputPolicyBits) + "\",\"transportPreferenceBits\":\""
        + std::to_string(transportPreferenceBits) + "\",\"topologyBits\":\""
        + std::to_string(topologyBits) + "\"}";
}

std::string intent_transaction(
    std::string_view kind,
    std::uint64_t generation,
    std::string_view localRole,
    std::string_view sourceTopology,
    std::string_view sinkPresentation,
    std::string_view inputPolicy,
    std::string_view transportPreference,
    std::string_view topology
) {
    return "{\"type\":\"capability_intent_v2\",\"kind\":\"" + std::string(kind)
        + "\",\"generation\":\"" + std::to_string(generation)
        + "\",\"negotiationVersion\":2,\"offererRole\":\"source\","
          "\"selectorRole\":\"sink\",\"projection\":\""
        + std::string(sourceTopology) + "\",\"transport\":\""
        + std::string(transportPreference) + "\",\"localRole\":\""
        + std::string(localRole) + "\",\"sourceTopology\":\""
        + std::string(sourceTopology) + "\",\"sinkPresentation\":\""
        + std::string(sinkPresentation) + "\",\"inputPolicy\":\""
        + std::string(inputPolicy) + "\",\"transportPreference\":\""
        + std::string(transportPreference) + "\",\"topology\":\""
        + std::string(topology) + "\"}";
}

void handshake_timer_lifecycle_paths() {
    Harness stalled;
    ReceiverSession v2(
        "windows-peer", "Windows Desk", {}, true, 82,
        kAllReceiverCapabilities, kAllIntentProductProfile, stalled.callbacks()
    );
    require(stalled.activeTimer.has_value(), "v2 Session starts with an independent timer");
    const auto stalledTimer = *stalled.activeTimer;
    v2.ingest(hello_control(1, 2));
    require(v2.state() == ReceiverSessionState::authenticating
                && std::find(stalled.order.begin(), stalled.order.end(), "claim")
                    != stalled.order.end()
                && stalled.releases.empty() && stalled.ready == 0
                && stalled.activeTimer == stalledTimer,
            "authenticated v2 Session retains its independent timer and claim while awaiting profile/offer");
    stalled.fire(v2, stalledTimer);
    stalled.fire(v2, stalledTimer);
    require(v2.state() == ReceiverSessionState::failed
                && stalled.releases == std::vector<std::uint64_t>{77}
                && stalled.ready == 0 && stalled.transportCloses == 1
                && control_json::string(payload(stalled.sent.back()), "reason") == "auth_timeout",
            "v2 profile/offer stall times out and releases the active owner exactly once");

    Harness oldHarness;
    ReceiverSession oldSession(
        "windows-peer", "Windows Desk", {}, true, 83,
        kAllReceiverCapabilities, kAllIntentProductProfile, oldHarness.callbacks()
    );
    require(oldHarness.activeTimer.has_value(), "old Session timer is armed");
    const auto staleTimer = *oldHarness.activeTimer;
    oldSession.close();
    oldSession.close();
    require(oldSession.state() == ReceiverSessionState::closed
                && !oldHarness.activeTimer.has_value()
                && oldHarness.cancelledTimers == std::vector{staleTimer}
                && oldHarness.transportCloses == 1,
            "close cancels the timer and closes transport once");
    oldHarness.fire(oldSession, staleTimer);
    require(oldSession.state() == ReceiverSessionState::closed
                && oldHarness.transportCloses == 1,
            "late timer callback after close is inert");

    Harness currentHarness;
    ReceiverSession currentSession(
        "windows-peer", "Windows Desk", {}, true, 84,
        kAllReceiverCapabilities, kAllIntentProductProfile, currentHarness.callbacks()
    );
    require(currentHarness.activeTimer.has_value()
                && currentHarness.activeTimer->token == staleTimer.token,
            "new Session may reuse a Rust timer token under a new generation");
    currentSession.handshake_timer_fired(staleTimer);
    require(currentSession.state() == ReceiverSessionState::waitingHello
                && currentHarness.activeTimer.has_value()
                && currentHarness.transportCloses == 0,
            "stale generation callback cannot kill the new Session");
    currentSession.close();
}

void capability_intent_v2_generation_91_path() {
    Harness harness;
    ReceiverSession session(
        "windows-peer", "Windows Desk", {}, true, 91,
        kAllReceiverCapabilities, kAllIntentProductProfile, harness.callbacks()
    );
    session.ingest(hello_control(1, 2));
    require(
        control_json::integer(payload(harness.sent.front()),
                              "capabilityIntentNegotiationVersion") == 2,
        "hello_ack explicitly advertises capability intent v2"
    );
    const auto peerProfile = intent_profile(
        91, "source", SC_COLLABORATION_INTENT_BIT_ROLE_SOURCE,
        SC_COLLABORATION_INTENT_BIT_SOURCE_APPLICATION,
        SC_COLLABORATION_INTENT_BIT_SINK_FULLSCREEN,
        SC_COLLABORATION_INTENT_BIT_INPUT_REQUEST_CONTROL,
        SC_COLLABORATION_INTENT_BIT_TRANSPORT_RELIABLE
            | SC_COLLABORATION_INTENT_BIT_TRANSPORT_LOWEST_LATENCY
            | SC_COLLABORATION_INTENT_BIT_TRANSPORT_AUTOMATIC,
        SC_COLLABORATION_INTENT_BIT_TOPOLOGY_LOCAL_MULTI_PEER
    );
    session.ingest(control(peerProfile));
    require(
        control_json::string(payload(harness.sent.back()), "type")
            == "capability_intent_profile_v2",
        "v2 receiver emits its product profile before accepting an offer"
    );
    require(
        payload(harness.sent.back())
            == R"({"type":"capability_intent_profile_v2","schemaVersion":2,"generation":"91","senderRole":"sink","localRoleBits":"2","sourceTopologyBits":"3840","sinkPresentationBits":"458752","inputPolicyBits":"117440512","transportPreferenceBits":"30064771072","topologyBits":"7696581394432"})",
        "generation 91 product profile is the complete injected six-axis signature"
    );

    const auto sentBeforeStale = harness.sent.size();
    session.ingest(control(intent_transaction(
        "offer", 90, "source", "application", "fullscreen",
        "request_control", "lowest_latency", "local_multi_peer"
    )));
    require(session.state() == ReceiverSessionState::authenticating
                && harness.sent.size() == sentBeforeStale,
            "stale offer generation is fenced without poisoning generation 91");

    session.ingest(control(intent_transaction(
        "offer", 91, "source", "application", "fullscreen",
        "request_control", "lowest_latency", "local_multi_peer"
    )));
    require(
        payload(harness.sent.back())
            == R"({"type":"capability_intent_v2","kind":"selection","generation":"91","negotiationVersion":2,"offererRole":"source","selectorRole":"sink","projection":"application","transport":"lowest_latency","localRole":"sink","sourceTopology":"application","sinkPresentation":"fullscreen","inputPolicy":"request_control","transportPreference":"lowest_latency","topology":"local_multi_peer"})",
        "Rust v2 selector emits the complete canonical generation 91 selection"
    );
    const auto commit91 = intent_transaction(
        "commit", 91, "sink", "application", "fullscreen",
        "request_control", "lowest_latency", "local_multi_peer"
    );
    session.ingest(control(commit91));
    require(session.state() == ReceiverSessionState::ready && harness.ready == 1
                && harness.bindings.size() == 1 && harness.bindings[0].intentV2
                && harness.bindings[0].projection == CapabilityProjection::application
                && harness.bindings[0].sinkPresentation
                    == capability_intent_v2_wire::CapabilityIntentV2SinkPresentation::fullscreen
                && harness.bindings[0].inputPolicy
                    == capability_intent_v2_wire::CapabilityIntentV2InputPolicy::request_control
                && harness.bindings[0].transportPreference
                    == capability_intent_v2_wire::CapabilityIntentV2TransportPreference::lowest_latency
                && harness.bindings[0].topology
                    == capability_intent_v2_wire::CapabilityIntentV2Topology::local_multi_peer,
            "complete Rust v2 binding is applied before Session Ready");
    session.ingest(control(commit91));
    require(session.state() == ReceiverSessionState::failed && harness.ready == 1
                && harness.bindings.size() == 1,
            "duplicate v2 commit fails closed without a second binding or Ready");
}

constexpr capability_intent_profile_v2_wire::CapabilityIntentProfileV2Axes
kExtendOnlyIntentProductProfile{
    .local_role_bits = SC_COLLABORATION_INTENT_BIT_ROLE_SINK,
    .source_topology_bits = SC_COLLABORATION_INTENT_BIT_SOURCE_EXTEND,
    .sink_presentation_bits = SC_COLLABORATION_INTENT_BIT_SINK_WINDOWED,
    .input_policy_bits = SC_COLLABORATION_INTENT_BIT_INPUT_REMOTE_CONTROL,
    .transport_preference_bits = SC_COLLABORATION_INTENT_BIT_TRANSPORT_RELIABLE,
    .topology_bits = SC_COLLABORATION_INTENT_BIT_TOPOLOGY_DIRECT,
};

constexpr capability_intent_profile_v2_wire::CapabilityIntentProfileV2Axes
kStandardIntentProductProfile{
    .local_role_bits = SC_COLLABORATION_INTENT_BIT_ROLE_SINK,
    .source_topology_bits = SC_COLLABORATION_INTENT_BIT_SOURCE_EXTEND
        | SC_COLLABORATION_INTENT_BIT_SOURCE_MIRROR
        | SC_COLLABORATION_INTENT_BIT_SOURCE_PRIMARY,
    .sink_presentation_bits = SC_COLLABORATION_INTENT_BIT_SINK_WINDOWED,
    .input_policy_bits = SC_COLLABORATION_INTENT_BIT_INPUT_REMOTE_CONTROL,
    .transport_preference_bits = SC_COLLABORATION_INTENT_BIT_TRANSPORT_RELIABLE,
    .topology_bits = SC_COLLABORATION_INTENT_BIT_TOPOLOGY_DIRECT,
};

std::string mirror_peer_profile(std::uint64_t generation) {
    return intent_profile(
        generation, "source", SC_COLLABORATION_INTENT_BIT_ROLE_SOURCE,
        SC_COLLABORATION_INTENT_BIT_SOURCE_MIRROR,
        SC_COLLABORATION_INTENT_BIT_SINK_WINDOWED,
        SC_COLLABORATION_INTENT_BIT_INPUT_REMOTE_CONTROL,
        SC_COLLABORATION_INTENT_BIT_TRANSPORT_RELIABLE,
        SC_COLLABORATION_INTENT_BIT_TOPOLOGY_DIRECT
    );
}

std::string mirror_transaction(std::string_view kind, std::uint64_t generation) {
    return intent_transaction(
        kind, generation, kind == "offer" ? "source" : "sink", "mirror", "windowed",
        "remote_control", "reliable", "direct"
    );
}

void view_only_cannot_send_phone_input() {
    Harness harness;
    auto product = kStandardIntentProductProfile;
    product.input_policy_bits |= SC_COLLABORATION_INTENT_BIT_INPUT_VIEW_ONLY;
    ReceiverSession session("windows-peer", "Windows Desk", {}, true, 109,
        kAllReceiverCapabilities, product, harness.callbacks());
    session.ingest(hello_control(1, 2));
    session.ingest(control(intent_profile(109, "source", SC_COLLABORATION_INTENT_BIT_ROLE_SOURCE,
        SC_COLLABORATION_INTENT_BIT_SOURCE_MIRROR, SC_COLLABORATION_INTENT_BIT_SINK_WINDOWED,
        SC_COLLABORATION_INTENT_BIT_INPUT_VIEW_ONLY, SC_COLLABORATION_INTENT_BIT_TRANSPORT_RELIABLE,
        SC_COLLABORATION_INTENT_BIT_TOPOLOGY_DIRECT)));
    session.ingest(control(intent_transaction("offer", 109, "source", "mirror", "windowed",
        "view_only", "reliable", "direct")));
    session.ingest(control(intent_transaction("commit", 109, "sink", "mirror", "windowed",
        "view_only", "reliable", "direct")));
    require(session.state() == ReceiverSessionState::ready, "actual VIEW_ONLY binding reaches Ready");
    InputEvent touch;
    touch.type = InputType::touchDown;
    touch.tool = InputTool::mouse;
    touch.pointerId = 1;
    touch.x = touch.y = 0.5F;
    require(!session.send_input(touch), "committed VIEW_ONLY session must reject absolute phone input");
}

void capability_intent_v2_product_profiles() {
    view_only_cannot_send_phone_input();
    Harness limitedHarness;
    ReceiverSession limitedSession(
        "windows-peer", "Windows Desk", {}, true, 92,
        kAllReceiverCapabilities, kExtendOnlyIntentProductProfile, limitedHarness.callbacks()
    );
    limitedSession.ingest(hello_control(1, 2));
    limitedSession.ingest(control(mirror_peer_profile(92)));
    limitedSession.ingest(control(mirror_transaction("offer", 92)));
    require(limitedSession.state() == ReceiverSessionState::failed
                && limitedHarness.ready == 0 && limitedHarness.bindings.empty(),
            "extend-only v2 profile denies mirror even when v1 bits claim it");

    Harness standardHarness;
    const auto v1Baseline = SC_CAPABILITY_BIT_MEDIA_RECEIVER
        | SC_CAPABILITY_BIT_PROJECTION_EXTEND | SC_CAPABILITY_BIT_TRANSPORT_TCP;
    ReceiverSession standardSession(
        "windows-peer", "Windows Desk", {}, true, 93,
        v1Baseline, kStandardIntentProductProfile, standardHarness.callbacks()
    );
    standardSession.ingest(hello_control(1, 2));
    standardSession.ingest(control(mirror_peer_profile(93)));
    standardSession.ingest(control(mirror_transaction("offer", 93)));
    require(control_json::string(payload(standardHarness.sent.back()), "kind") == "selection",
            "Standard v2 profile authorizes mirror without consulting v1 bits");
    standardSession.ingest(control(mirror_transaction("commit", 93)));
    require(standardSession.state() == ReceiverSessionState::ready && standardHarness.ready == 1
                && standardHarness.bindings.size() == 1
                && standardHarness.bindings[0].projection == CapabilityProjection::mirror,
            "Standard mirror commits through Rust v2 before Ready");
    const auto& profile = standardHarness.bindings[0].peerProfile;
    require(profile.local_role_bits == SC_COLLABORATION_INTENT_BIT_ROLE_SOURCE
        && profile.source_topology_bits == SC_COLLABORATION_INTENT_BIT_SOURCE_MIRROR
        && profile.sink_presentation_bits == SC_COLLABORATION_INTENT_BIT_SINK_WINDOWED
        && profile.input_policy_bits == SC_COLLABORATION_INTENT_BIT_INPUT_REMOTE_CONTROL
        && profile.transport_preference_bits == SC_COLLABORATION_INTENT_BIT_TRANSPORT_RELIABLE
        && profile.topology_bits == SC_COLLABORATION_INTENT_BIT_TOPOLOGY_DIRECT,
        "CONNECTED preserves authenticated exact peer axes for native control consumer");
}

void capability_intent_v2_fail_closed_paths() {
    Harness duplicateProfile;
    ReceiverSession duplicateProfileSession(
        "windows-peer", "Windows Desk", {}, true, 94,
        kAllReceiverCapabilities, kAllIntentProductProfile, duplicateProfile.callbacks()
    );
    duplicateProfileSession.ingest(hello_control(1, 2));
    const auto profile94 = mirror_peer_profile(94);
    duplicateProfileSession.ingest(control(profile94));
    duplicateProfileSession.ingest(control(profile94));
    require(duplicateProfileSession.state() == ReceiverSessionState::failed,
            "duplicate v2 profile fails closed");

    Harness mixed;
    ReceiverSession mixedSession(
        "windows-peer", "Windows Desk", {}, true, 95,
        kAllReceiverCapabilities, kAllIntentProductProfile, mixed.callbacks()
    );
    mixedSession.ingest(hello_control(1, 2));
    mixedSession.ingest(control(capability_envelope(
        "offer", 95,
        SC_CAPABILITY_BIT_MEDIA_HOST | SC_CAPABILITY_BIT_PROJECTION_EXTEND
            | SC_CAPABILITY_BIT_TRANSPORT_TCP,
        "extend"
    )));
    require(mixedSession.state() == ReceiverSessionState::failed,
            "legacy capability mixed into v2 fails closed");

    Harness malformed;
    ReceiverSession malformedSession(
        "windows-peer", "Windows Desk", {}, true, 96,
        kAllReceiverCapabilities, kAllIntentProductProfile, malformed.callbacks()
    );
    malformedSession.ingest(hello_control(1, 2));
    malformedSession.ingest(control(
        R"({"type":"capability_intent_profile_v2","schemaVersion":2,"schemaVersion":2,"generation":"96","senderRole":"source","localRoleBits":"1","sourceTopologyBits":"512","sinkPresentationBits":"65536","inputPolicyBits":"33554432","transportPreferenceBits":"4294967296","topologyBits":"1099511627776"})"
    ));
    require(malformedSession.state() == ReceiverSessionState::failed,
            "duplicate strict profile member fails closed");

    Harness wrongRole;
    ReceiverSession wrongRoleSession(
        "windows-peer", "Windows Desk", {}, true, 97,
        kAllReceiverCapabilities, kAllIntentProductProfile, wrongRole.callbacks()
    );
    wrongRoleSession.ingest(hello_control(1, 2));
    wrongRoleSession.ingest(control(intent_profile(
        97, "sink", SC_COLLABORATION_INTENT_BIT_ROLE_SINK,
        SC_COLLABORATION_INTENT_BIT_SOURCE_MIRROR,
        SC_COLLABORATION_INTENT_BIT_SINK_WINDOWED,
        SC_COLLABORATION_INTENT_BIT_INPUT_REMOTE_CONTROL,
        SC_COLLABORATION_INTENT_BIT_TRANSPORT_RELIABLE,
        SC_COLLABORATION_INTENT_BIT_TOPOLOGY_DIRECT
    )));
    require(wrongRoleSession.state() == ReceiverSessionState::failed,
            "peer profile role mismatch fails closed");

    Harness inconsistent;
    ReceiverSession inconsistentSession(
        "windows-peer", "Windows Desk", {}, true, 98,
        kAllReceiverCapabilities, kAllIntentProductProfile, inconsistent.callbacks()
    );
    inconsistentSession.ingest(hello_control(1, 2));
    inconsistentSession.ingest(control(mirror_peer_profile(98)));
    inconsistentSession.ingest(control(
        R"({"type":"capability_intent_v2","kind":"offer","generation":"98","negotiationVersion":2,"offererRole":"source","selectorRole":"sink","projection":"mirror","transport":"reliable","localRole":"source","sourceTopology":"extend","sinkPresentation":"windowed","inputPolicy":"remote_control","transportPreference":"reliable","topology":"direct"})"
    ));
    require(inconsistentSession.state() == ReceiverSessionState::failed,
            "inconsistent v2 six-axis offer fails closed");

    Harness duplicateOffer;
    ReceiverSession duplicateOfferSession(
        "windows-peer", "Windows Desk", {}, true, 99,
        kAllReceiverCapabilities, kAllIntentProductProfile, duplicateOffer.callbacks()
    );
    duplicateOfferSession.ingest(hello_control(1, 2));
    duplicateOfferSession.ingest(control(mirror_peer_profile(99)));
    const auto offer99 = mirror_transaction("offer", 99);
    duplicateOfferSession.ingest(control(offer99));
    duplicateOfferSession.ingest(control(offer99));
    require(duplicateOfferSession.state() == ReceiverSessionState::failed,
            "duplicate v2 offer fails closed");
}

void capability_fail_closed_paths() {
    typed_projection_path(
        CapabilityProjection::mirror, "mirror", SC_CAPABILITY_BIT_PROJECTION_MIRROR
    );
    typed_projection_path(
        CapabilityProjection::primary, "primary", SC_CAPABILITY_BIT_PROJECTION_PRIMARY
    );

    Harness legacyMirror;
    ReceiverSession noLegacyDowngrade(
        "windows-peer", "Windows Desk", {}, true, 22, kAllReceiverCapabilities,
        kAllIntentProductProfile,
        legacyMirror.callbacks()
    );
    noLegacyDowngrade.ingest(hello_control(
        std::nullopt, std::nullopt, SC_SESSION_HELLO_PROJECTION_MIRROR_V1));
    require(noLegacyDowngrade.state() == ReceiverSessionState::failed
                && legacyMirror.ready == 0 && legacyMirror.bindings.empty()
                && control_json::string(payload(legacyMirror.sent.back()), "reason")
                    == "capability_failed",
            "legacy peer cannot silently downgrade mirror to extend");

    Harness unauthorized;
    const auto baseline = SC_CAPABILITY_BIT_MEDIA_RECEIVER
        | SC_CAPABILITY_BIT_PROJECTION_EXTEND | SC_CAPABILITY_BIT_TRANSPORT_TCP;
    ReceiverSession denied(
        "windows-peer", "Windows Desk", {}, true, 23, baseline,
        kAllIntentProductProfile, unauthorized.callbacks()
    );
    denied.ingest(hello_control(1, std::nullopt, SC_SESSION_HELLO_PROJECTION_MIRROR_V1));
    denied.ingest(control(capability_envelope(
        "offer", 902,
        SC_CAPABILITY_BIT_MEDIA_HOST | SC_CAPABILITY_BIT_PROJECTION_MIRROR
            | SC_CAPABILITY_BIT_TRANSPORT_TCP,
        "mirror"
    )));
    require(denied.state() == ReceiverSessionState::failed && unauthorized.ready == 0,
            "edition bits fail closed before unauthorized mirror can bind");

    Harness malformed;
    ReceiverSession malformedEnvelope(
        "windows-peer", "Windows Desk", {}, true, 24, kAllReceiverCapabilities,
        kAllIntentProductProfile,
        malformed.callbacks()
    );
    malformedEnvelope.ingest(hello_control(1));
    malformedEnvelope.ingest(control(
        R"({"type":"capability","capabilityEnvelope":{"kind":"offer","generation":24,"version":1,"capabilities":"65793","offererRole":"host","selectorRole":"receiver","projection":"extend","transport":"tcp"}})"
    ));
    require(malformedEnvelope.state() == ReceiverSessionState::failed && malformed.ready == 0,
            "non-string generation violates the shared envelope and fails closed");

    Harness malformedVersion;
    ReceiverSession badVersion(
        "windows-peer", "Windows Desk", {}, true, 25, kAllReceiverCapabilities,
        kAllIntentProductProfile,
        malformedVersion.callbacks()
    );
    badVersion.ingest(control(
        R"({"type":"hello","protocolVersion":2,"authVersion":1,"peerId":"mac-peer","desiredRole":"host","capabilityNegotiationVersion":"1"})"
    ));
    require(badVersion.state() == ReceiverSessionState::failed
                && malformedVersion.ready == 0,
            "typed hello version must remain a JSON integer");

    Harness bindingFailure;
    bindingFailure.applyBinding = false;
    ReceiverSession cannotApply(
        "windows-peer", "Windows Desk", {}, true, 26, kAllReceiverCapabilities,
        kAllIntentProductProfile,
        bindingFailure.callbacks()
    );
    cannotApply.ingest(hello_control());
    require(cannotApply.state() == ReceiverSessionState::failed
                && bindingFailure.bindings.size() == 1 && bindingFailure.ready == 0,
            "platform binding failure is returned to ScSession and fails closed");
}

void canonical_session_control_wire_path() {
    Harness harness;
    ReceiverSession session(
        "windows-peer", "Windows Desk", {}, true, 101,
        kAllReceiverCapabilities, kAllIntentProductProfile, harness.callbacks()
    );
    session.ingest(control(R"({"type":"ping","seq":7,"t0":123456789})"));
    const auto reply = payload(harness.sent.back());
    ScSessionControlWireV1 decoded{};
    decoded.struct_size = sizeof(decoded);
    decoded.api_version = SC_API_VERSION_V1;
    require(sc_session_control_wire_decode_v1(
                reinterpret_cast<const std::uint8_t*>(reply.data()), reply.size(), &decoded) == SC_OK
                && decoded.kind == SC_SESSION_CONTROL_KIND_PONG_V1
                && decoded.sequence == 7 && decoded.t0 == 123456789
                && (decoded.presence & (SC_SESSION_CONTROL_FIELD_T0_V1
                    | SC_SESSION_CONTROL_FIELD_T1_V1))
                    == (SC_SESSION_CONTROL_FIELD_T0_V1 | SC_SESSION_CONTROL_FIELD_T1_V1),
            "ping/pong is encoded and decoded only by the canonical Rust CONTROL codec");
    session.ingest(control(R"({"type":"bye"})"));
    require(session.state() == ReceiverSessionState::closed,
            "canonical bye closes the Rust session exactly once");
}

void receiver_recovery_anchor_path() {
    RustReceiverPresentation presentation(true, ReceiverInputState::unavailable);
    require(presentation.available(), "receiver recovery presentation owner available");
    require(presentation.apply({
                .fact = ReceiverPresentationFact::admissionAccepted,
                .generation = 111,
            }).accepted,
            "receiver recovery admission accepted");
    require(presentation.apply({
                .fact = ReceiverPresentationFact::capabilityCommitted,
                .generation = 111,
                .first = static_cast<std::uint32_t>(ReceiverProjectionMode::extend),
            }).accepted,
            "receiver recovery capability committed");
    require(presentation.apply({
                .fact = ReceiverPresentationFact::sessionReady,
                .generation = 111,
            }).accepted,
            "receiver recovery session ready");
    require(presentation.apply({
                .fact = ReceiverPresentationFact::mediaConfigured,
                .generation = 111,
                .first = 1920,
                .second = 1080,
            }).accepted,
            "receiver recovery media configured");
    require(presentation.apply({
                .fact = ReceiverPresentationFact::mediaAnchorPresented,
                .generation = 111,
            }).accepted,
            "receiver recovery initial anchor presented");
    require(presentation.snapshot().phase == ReceiverPhase::streaming
            && presentation.snapshot().anchorPresented,
            "receiver is presenting before media recovery");

    std::uint64_t now = 10;
    ReceiverProgressDriver progress({
        .projectionChanged = [&presentation](const ReceiverProgressProjection& value) {
            require(presentation.apply({
                        .fact = ReceiverPresentationFact::mediaProgress,
                        .generation = 111,
                        .first = static_cast<std::uint32_t>(value.phase),
                        .second = static_cast<std::uint32_t>(value.bottleneck),
                        .third = static_cast<std::uint32_t>(value.fatalReason),
                        .revision = value.revision,
                    }).accepted,
                    "receiver recovery progress reaches presentation");
        },
    }, [&now] { return now++; });
    ReceiverRecoveryTracker recoveryTracker;
    std::uint64_t decoderGeneration = 2;
    Harness harness;
    harness.armRecovery = [&progress, &recoveryTracker, &decoderGeneration](
        const ReceiverMediaRecoveryIdentity& identity
    ) {
        const auto armed = recoveryTracker.arm(identity, decoderGeneration);
        if (armed != ReceiverMediaRecoveryArmResult::armed) return armed;
        return progress.begin(decoderGeneration)
            ? armed : ReceiverMediaRecoveryArmResult::rejected;
    };
    ReceiverSession session(
        "windows-peer", "Windows Desk", {}, true, 111,
        kAllReceiverCapabilities, kAllIntentProductProfile, harness.callbacks()
    );
    session.ingest(hello_control());
    require(session.state() == ReceiverSessionState::ready,
            "receiver is ready before media recovery");
    session.ingest(recovery_anchor_control(7001, 41, 9001));
    require(session.state() == ReceiverSessionState::ready
                && harness.transportCloses == 0
                && harness.recoveryAnchors == std::vector{
                    ReceiverMediaRecoveryIdentity{7001, 41, 9001}},
            "canonical recovery anchor reaches one typed platform effect");
    session.ingest(recovery_anchor_control(7001, 41, 9001));
    session.ingest(recovery_anchor_control(7001, 40, 9999));
    decoderGeneration = 3;
    session.ingest(recovery_anchor_control(7001, 41, 9002));
    require(session.state() == ReceiverSessionState::ready
                && harness.transportCloses == 0
                && harness.recoveryAnchors.size() == 4
                && harness.recoveryAnchors.back()
                    == ReceiverMediaRecoveryIdentity{7001, 41, 9002},
            "equal and older anchors are ignored while a newer retry replaces pending identity");

    progress.recovery_started(3);
    require(presentation.apply({
                .fact = ReceiverPresentationFact::mediaRecoveryStarted,
                .generation = 111,
                .reason = ReceiverPresentationReason::decoderBacklog,
            }).accepted
            && presentation.snapshot().phase == ReceiverPhase::recovering
            && !presentation.snapshot().anchorDecoded
            && !presentation.snapshot().anchorPresented,
            "recovery clears stale presentation and projects recovering");

    require(recoveryTracker.awaiting_anchor(),
            "receiver-native tracker retains the exact peer anchor identity");
    require(!recoveryTracker.admit(2, 7001, 9002, true)
                && !recoveryTracker.admit(3, 7001, 9001, true)
                && !recoveryTracker.admit(3, 7001, 9002, false),
            "stale decoder generation and non-matching frames cannot escape recovery");
    const auto recoveryId = recoveryTracker.admit(3, 7001, 9002, true);
    require(recoveryId == 41, "matching fresh anchor binds the recovery transaction");
    progress.receiver_complete(3, 9002, true);
    const ReceiverMediaRecoveryFrameFact fact{3, 7001, *recoveryId, 9002, true};
    progress.decoder_submit(3, 9002);
    const auto accepted = recoveryTracker.advance(
        ReceiverMediaRecoveryStage::decoderAccepted, fact
    );
    require(accepted && session.complete_media_recovery(
                *accepted, ReceiverMediaRecoveryStage::decoderAccepted),
            "decoder acceptance emits the typed recovery acceptance");
    ScMediaRecoveryWireV1 acceptedWire{};
    acceptedWire.struct_size = sizeof(acceptedWire);
    acceptedWire.api_version = SC_API_VERSION_V1;
    const auto acceptedPayload = payload(harness.sent.back());
    require(sc_media_recovery_wire_decode_v1(
                reinterpret_cast<const std::uint8_t*>(acceptedPayload.data()),
                acceptedPayload.size(), &acceptedWire) == SC_OK
                && acceptedWire.message_type == SC_MEDIA_RECOVERY_WIRE_ACCEPTED
                && acceptedWire.generation == 7001 && acceptedWire.recovery_id == 41
                && acceptedWire.source_frame_id == 9002,
            "anchor_accepted uses the canonical Rust wire identity");

    progress.decoder_output(3, 9002);
    const auto output = recoveryTracker.advance(
        ReceiverMediaRecoveryStage::decoderOutput, fact
    );
    require(output && session.complete_media_recovery(
                *output, ReceiverMediaRecoveryStage::decoderOutput),
            "decoder output emits the typed recovery output");
    ScMediaRecoveryWireV1 outputWire{};
    outputWire.struct_size = sizeof(outputWire);
    outputWire.api_version = SC_API_VERSION_V1;
    const auto outputPayload = payload(harness.sent.back());
    require(sc_media_recovery_wire_decode_v1(
                reinterpret_cast<const std::uint8_t*>(outputPayload.data()),
                outputPayload.size(), &outputWire) == SC_OK
                && outputWire.message_type == SC_MEDIA_RECOVERY_WIRE_OUTPUT
                && outputWire.generation == 7001 && outputWire.recovery_id == 41
                && outputWire.source_frame_id == 9002
                && presentation.snapshot().phase == ReceiverPhase::streaming
                && presentation.snapshot().anchorDecoded,
            "fresh matching anchor returns the Receiver to presentation");
    require(!recoveryTracker.awaiting_anchor()
                && recoveryTracker.arm({7001, 41, 9002}, 4)
                    == ReceiverMediaRecoveryArmResult::ignored
                && recoveryTracker.arm({7001, 40, 9999}, 4)
                    == ReceiverMediaRecoveryArmResult::ignored
                && !recoveryTracker.awaiting_anchor(),
            "completed identity rejects delayed duplicate and older anchors");
    recoveryTracker.reset();
    require(recoveryTracker.arm({7001, 41, 9002}, 4)
                == ReceiverMediaRecoveryArmResult::armed,
            "pipeline configure or stop reset clears retained identity");
}

}  // namespace

int main() {
    enrollment_path(true);
    trusted_local_path();
    final_completion_outside_admission_lock();
    final_ack_requires_real_writer_completion();
    known_secret_and_ordering();
    enrollment_path();
    fail_closed_paths();
    handshake_timer_lifecycle_paths();
    capability_intent_v2_generation_91_path();
    capability_intent_v2_product_profiles();
    capability_intent_v2_fail_closed_paths();
    capability_fail_closed_paths();
    canonical_session_control_wire_path();
    receiver_recovery_anchor_path();
    std::cout << "Windows active ReceiverSession tests passed\n";
    return 0;
}
