#pragma once

#include "core/rust_media_ledger.hpp"
#include "core/rust_capability.hpp"
#include "core/rust_secure_connection.hpp"
#include "core/capability_intent_profile_v2_wire.hpp"
#include "superconnect_capability.h"
#include "superconnect_collaboration_intent.h"
#include "superconnect_receiver_progress.h"
#include "superconnect_session.h"

#include <array>
#include <cstdint>
#include <functional>
#include <memory>
#include <optional>
#include <span>
#include <string>
#include <string_view>
#include <unordered_map>
#include <vector>

namespace superconnect {

inline constexpr std::uint64_t kSourceMirrorCapabilities =
    SC_CAPABILITY_BIT_MEDIA_HOST
    | SC_CAPABILITY_BIT_PROJECTION_MIRROR
    | SC_CAPABILITY_BIT_TRANSPORT_TCP;

enum class SourceSessionState : std::uint8_t {
    idle,
    connecting,
    authenticating,
    negotiating,
    ready,
    streaming,
    closing,
    closed,
    failed,
};

struct SourceVideoConfig {
    std::uint32_t width = 1920;
    std::uint32_t height = 1080;
    std::uint32_t refreshRate = 60;
    std::uint64_t streamEpoch = 1;
};

/// The source credential owner keeps secret storage and entropy outside this session reducer.
class SourceAuthenticator {
public:
    enum class CredentialState : std::uint8_t { missing, present, unavailable };

    struct AuthProof {
        std::array<std::uint8_t, 32> proof{};
        std::array<std::uint8_t, 32> localChallenge{};
    };

    virtual ~SourceAuthenticator() = default;
    [[nodiscard]] virtual std::optional<std::array<std::uint8_t, 65>>
    local_enrollment_public_key() = 0;
    virtual CredentialState load_credential(std::string_view peerId) = 0;
    virtual bool open_enrollment(
        std::string_view peerId,
        std::span<const std::uint8_t> peerPublicKey,
        std::span<const std::uint8_t> sealedSecret,
        std::span<const std::uint8_t> salt,
        std::span<const std::uint8_t> aeadNonce
    ) = 0;
    [[nodiscard]] virtual std::optional<AuthProof> create_auth_proof(
        std::string_view peerId,
        std::span<const std::uint8_t> responderChallenge
    ) = 0;
    [[nodiscard]] virtual bool verify_mutual_proof(
        std::string_view peerId,
        std::span<const std::uint8_t> localChallenge,
        std::span<const std::uint8_t> proof
    ) = 0;
    [[nodiscard]] virtual std::optional<RustSecureRecordMaterial> record_material(
        std::string_view peerId
    ) = 0;
    virtual bool write_credential(std::string_view peerId) = 0;
    virtual void reset() noexcept = 0;
};

struct SourceCapabilityBinding {
    std::uint8_t localRole = SC_CAPABILITY_ROLE_HOST;
    std::uint8_t peerRole = SC_CAPABILITY_ROLE_RECEIVER;
    std::uint8_t projection = SC_CAPABILITY_PROJECTION_MIRROR;
    std::uint8_t sourceTopology = SC_COLLABORATION_INTENT_SOURCE_MIRROR;
    std::uint8_t sinkPresentation = SC_COLLABORATION_INTENT_SINK_WINDOWED;
    std::uint8_t inputPolicy = SC_COLLABORATION_INTENT_INPUT_VIEW_ONLY;
    std::uint8_t transportPreference = SC_COLLABORATION_INTENT_TRANSPORT_RELIABLE;
    std::uint8_t topology = SC_COLLABORATION_INTENT_TOPOLOGY_DIRECT;
    bool negotiated = false;
};

enum class SourceHandshakeStage : std::uint8_t { dialing, awaitingPeer, authenticating };

struct SourceSessionCallbacks {
    using WriteCompletion = std::function<void(bool)>;

    /// openTransport only starts the native transport. The owner reports completion with
    /// transport_opened(operation) after the actual socket connection is established.
    std::function<bool(std::uint64_t operation)> openTransport;
    /// write completion is the exact native write result, not queue acceptance.
    std::function<bool(std::vector<std::uint8_t>, WriteCompletion)> write;
    std::function<bool(std::uint64_t token)> armHandshakeTimer;
    std::function<void(std::uint64_t token)> cancelHandshakeTimer;
    // Only validated transport and HELLO_ACK transitions may change the native deadline.
    std::function<bool(std::uint64_t token, SourceHandshakeStage)> advanceHandshakeTimer;
    std::function<void(SourceSessionState)> onState;
    std::function<void()> onReady;
    std::function<void()> onStreaming;
    std::function<void()> onCloseTransport;
    std::function<void(std::uint32_t reason)> onRequestKeyframe;
    std::function<void(const ScReceiverProgressWireV1&)> onReceiverProgress;
    std::function<void(std::string)> onLog;
    std::function<bool(const SourceCapabilityBinding&)> onCapabilityBinding;
};

/// Transport-independent Windows initiator/host owner over the canonical Rust Session + Record.
/// It consumes typed network bytes and exposes native effects.
class SourceSession final {
public:
    SourceSession(
        std::string localPeerId,
        std::string deviceName,
        SourceVideoConfig videoConfig,
        std::shared_ptr<SourceAuthenticator> authenticator,
        SourceSessionCallbacks callbacks,
        std::uint64_t generation,
        std::uint64_t authorizedCapabilities = kSourceMirrorCapabilities
    );
    ~SourceSession();

    SourceSession(const SourceSession&) = delete;
    SourceSession& operator=(const SourceSession&) = delete;

    void start();
    void stop();
    void transport_opened(std::uint64_t operation);
    void transport_closed();
    void transport_failed();
    void handshake_timer_fired(std::uint64_t token);
    void ingest(std::span<const std::uint8_t> bytes);

    [[nodiscard]] bool send_video(
        std::span<const std::uint8_t> annexB,
        std::uint64_t sourceFrameId,
        std::uint32_t captureTimeMs,
        bool keyframe
    );
    [[nodiscard]] SourceSessionState state() const noexcept { return state_; }
    [[nodiscard]] std::uint64_t generation() const noexcept { return generation_; }
    [[nodiscard]] bool snapshot(ScSecureConnectionSnapshotV1& output) const noexcept;
    [[nodiscard]] bool records_active() const noexcept;
    [[nodiscard]] bool can_accept_video() const noexcept;
    [[nodiscard]] bool video_config_sent() const noexcept { return videoConfigReady_; }

private:
    struct Artifact {
        std::vector<std::uint8_t> bytes;
    };
    struct Enrollment {
        std::uint64_t operation = 0;
        std::uint64_t peerKeyArtifact = 0;
    };
    struct WriteIdentity {
        std::uint64_t generation = 0;
        std::uint64_t operation = 0;

        friend bool operator==(const WriteIdentity&, const WriteIdentity&) = default;
    };

    void begin_generation();
    void apply_event(const ScSessionEventV1& event);
    void execute(const RustSecureConnectionEffectBatch& effects);
    void execute_session(const ScSessionEffectV1& effect);
    void route(const RustSecureInboundFrame& frame);
    void route_control(std::span<const std::uint8_t> payload, const ScControlEnvelopeV1& envelope);
    void receive_hello_ack(std::span<const std::uint8_t> payload);
    void receive_auth_ack(std::span<const std::uint8_t> payload);
    void receive_pair_secret(std::span<const std::uint8_t> payload);
    void receive_capability_profile(std::span<const std::uint8_t> payload);
    void receive_capability_intent(std::span<const std::uint8_t> payload);
    void load_credential(const ScSessionEffectV1& effect);
    void create_auth_proof(const ScSessionEffectV1& effect);
    void verify_mutual_proof(const ScSessionEffectV1& effect);
    void write_credential(const ScSessionEffectV1& effect);
    void begin_capabilities(std::uint64_t operation);
    void apply_capability_event(const RustCapabilityIntentEvent& event);
    void finish_capabilities(bool success);
    void send_hello(const ScSessionEffectV1& effect);
    void send_auth(const ScSessionEffectV1& effect);
    void send_video_config();
    bool send_control(
        std::span<const std::uint8_t> payload,
        std::function<void(bool)> completion = {}
    );
    void handle_write_failure(std::string_view message);
    void fail(std::string message);
    void finish_transport_closed();
    void transition(SourceSessionState next);
    void clear_sensitive() noexcept;
    std::uint64_t add_artifact(std::span<const std::uint8_t> bytes);
    const std::vector<std::uint8_t>* artifact(std::uint64_t id) const noexcept;
    std::vector<std::uint8_t>* artifact(std::uint64_t id) noexcept;
    void remove_artifact(std::uint64_t id) noexcept;
    [[nodiscard]] std::optional<std::string> encode_hello(const ScSessionEffectV1& effect);
    [[nodiscard]] std::optional<std::string> encode_auth(
        std::uint8_t kind,
        std::span<const std::uint8_t> proof,
        std::span<const std::uint8_t> challenge
    ) const;
    [[nodiscard]] std::optional<std::string> encode_capability(
        const ScCapabilityIntentEffectV2& effect
    ) const;

    std::string localPeerId_;
    std::string deviceName_;
    SourceVideoConfig videoConfig_;
    std::shared_ptr<SourceAuthenticator> authenticator_;
    SourceSessionCallbacks callbacks_;
    std::uint64_t authorizedCapabilities_ = kSourceMirrorCapabilities;
    std::unique_ptr<RustSecureConnection> connection_;
    std::unique_ptr<RustMediaLedger> mediaLedger_;
    std::unique_ptr<RustCapabilityIntentNegotiation> capability_;
    SourceSessionState state_ = SourceSessionState::idle;
    std::uint64_t generation_ = 0;
    std::uint64_t transportOperation_ = 0;
    std::uint64_t handshakeTimer_ = 0;
    std::uint64_t lastInboundGeneration_ = 0;
    std::uint64_t nextArtifact_ = 2;
    std::uint64_t peerEnrollmentKeyArtifact_ = 0;
    std::optional<Enrollment> enrollment_;
    std::string peerId_;
    std::string peerName_ = "Receiver";
    std::unordered_map<std::uint64_t, Artifact> artifacts_;
    std::size_t capabilityWrites_ = 0;
    std::uint64_t capabilityOperation_ = 0;
    bool capabilityProfileReceived_ = false;
    bool capabilityCommitted_ = false;
    bool capabilityConnected_ = false;
    bool capabilityBindingApplied_ = false;
    bool capabilityFailed_ = false;
    bool ready_ = false;
    bool videoConfigReady_ = false;
    bool streaming_ = false;
    bool videoConfigWritePending_ = false;
    std::optional<WriteIdentity> pendingVideoWrite_;
    std::uint64_t pendingVideoToken_ = 0;
    std::uint64_t nextWriteOperation_ = 1;
    bool closeRequested_ = false;
    bool terminal_ = false;
};

}  // namespace superconnect
