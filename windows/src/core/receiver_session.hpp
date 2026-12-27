#pragma once

#include "core/frame_codec.hpp"
#include "core/input_codec.hpp"
#include "core/receiver_media_recovery.hpp"
#include "core/received_video_access_unit.hpp"
#include "superconnect_auth_v1.h"
#include "superconnect_session.h"
#include "superconnect_control_envelope.h"
#include "core/receiver_session_handshake_timer.hpp"
#include "core/capability_intent_profile_v2_wire.hpp"
#include "core/capability_intent_v2_wire.hpp"
#ifdef SUPERCONNECT_HAS_RUST_SECURE_CONNECTION
#include "core/receiver_staged_ingress.hpp"
#elif defined(SUPERCONNECT_HAS_RUST_SESSION)
#include "core/rust_session.hpp"
#endif
#ifdef SUPERCONNECT_HAS_RUST_CAPABILITY
#include "core/rust_capability.hpp"
#endif
#ifdef SUPERCONNECT_HAS_RUST_RECEIVER_PROGRESS
#include "media/receiver_progress_feedback.hpp"
#endif

#include <atomic>
#include <cstdint>
#include <functional>
#include <memory>
#include <mutex>
#include <optional>
#include <span>
#include <string>
#include <string_view>
#include <unordered_map>
#include <vector>

namespace superconnect {

struct ReceiverCaps {
    int width = 1920;
    int height = 1080;
    int refreshRate = 60;
    float scale = 1.0F;
};

struct VideoConfig {
    int width = 0;
    int height = 0;
    int refreshRate = 0;
    std::string codec = "h264";
    std::string hdr = "off";
    bool lowLatency = false;
};

enum class CapabilityMediaRole : std::uint8_t {
    host = 1,
    receiver = 2,
};

enum class CapabilityProjection : std::uint8_t {
    extend = 1,
    mirror = 2,
    primary = 3,
    application = 4,
};

struct ReceiverCapabilityBinding {
    CapabilityMediaRole localRole = CapabilityMediaRole::receiver;
    CapabilityMediaRole peerRole = CapabilityMediaRole::host;
    CapabilityProjection projection = CapabilityProjection::extend;
    bool negotiated = false;
    bool intentV2 = false;
    capability_intent_v2_wire::CapabilityIntentV2SinkPresentation sinkPresentation =
        capability_intent_v2_wire::CapabilityIntentV2SinkPresentation::windowed;
    capability_intent_v2_wire::CapabilityIntentV2InputPolicy inputPolicy =
        capability_intent_v2_wire::CapabilityIntentV2InputPolicy::remote_control;
    capability_intent_v2_wire::CapabilityIntentV2TransportPreference transportPreference =
        capability_intent_v2_wire::CapabilityIntentV2TransportPreference::reliable;
    capability_intent_v2_wire::CapabilityIntentV2Topology topology =
        capability_intent_v2_wire::CapabilityIntentV2Topology::direct;
    // Authenticated profile retained verbatim; a resolved bit alone is not source consent.
    capability_intent_profile_v2_wire::CapabilityIntentProfileV2Axes peerProfile{};
};

enum class ReceiverSessionState : std::uint8_t {
    waitingHello,
    authenticating,
    ready,
    closed,
    failed,
};

struct ReceiverSessionCallbacks {
    /// Normal sends synchronously admit to the FIFO and must not reenter this session.
    /// Only the network owner's final close may wait for completion, after the send fence.
    /// `replaceable` is true only for pointer movement that may be coalesced under backpressure.
    /// CONTROL, clicks and keyboard edges are always non-replaceable.
    std::function<bool(std::vector<std::uint8_t>, bool replaceable)> send;
    /// Reliable but replaceable diagnostics lane. A rejected sample is never a
    /// session or media failure; the next one-second snapshot supersedes it.
    std::function<bool(std::vector<std::uint8_t>)> sendReceiverProgress;
    /// Returns only after the exact final ACK reaches WinSock send_all completion. The platform
    /// must bind the completion to both reducer operation and session generation.
    std::function<bool(
        std::vector<std::uint8_t>, std::uint64_t operation, std::uint64_t generation
    )> sendFinalAckAndWait;
    std::function<void(const VideoConfig&)> onVideoConfig;
    std::function<void(const ReceivedVideoAccessUnitView&)> onVideoFrame;
    /// Arms native decoder/presentation recovery without performing codec work on this network
    /// callback. False means the platform could not establish the typed recovery fence.
    std::function<ReceiverMediaRecoveryArmResult(
        const ReceiverMediaRecoveryIdentity&
    )> onRecoveryAnchor;
    std::function<void(ReceiverSessionState)> onState;
    /// Emitted exactly once, only after the final acknowledgement and capability commit.
    std::function<void()> onReady;
    std::function<void(std::string)> onLog;
    /// Called only for a new enrollment before its secret is sent to the peer.
    /// The platform driver uses it to replace the authentication timer.
    std::function<bool()> onPairingPrompt;
    /// Called after authentication succeeds but before hello_ack/auth_ack is emitted.
    /// Missing or rejected admission fails closed and the session never becomes ready.
    std::function<std::optional<std::uint64_t>()> onAuthenticationReady;
    std::function<void(std::uint64_t)> onReleaseAdmission;
    std::function<void()> onCloseTransport;
    /// Applies a binding only after Rust capability negotiation commits it. Product/edition code
    /// supplies authorized bits separately and never decides protocol fallback in this callback.
    std::function<bool(const ReceiverCapabilityBinding&)> onCapabilityBinding;
    /// Presentation-only observer. The session reducer still owns the approval decision.
    std::function<void(bool approved)> onEnrollmentDecision;
    /// Executes Rust Session timer effects. The platform clock owns only deadline scheduling;
    /// generation and token remain reducer identities and must round-trip unchanged.
    std::function<bool(ReceiverSessionTimerContext)> onArmHandshakeTimer;
    std::function<void(ReceiverSessionTimerContext)> onCancelHandshakeTimer;
};

struct AuthChallenge {
    bool enrollment = false;
    std::array<std::uint8_t, 65> ephemeralPublicKey{};
    std::array<std::uint8_t, SC_AUTH_NONCE_BYTES> nonce{};
    std::array<std::uint8_t, SC_AUTH_SEALED_SECRET_BYTES> encryptedSecret{};
    std::array<std::uint8_t, SC_AUTH_PAIRING_SALT_BYTES> salt{};
    std::array<std::uint8_t, SC_AUTH_AEAD_NONCE_BYTES> aeadNonce{};
};

/// Platform authentication/persistence seam for SC-AUTH-v1. Windows routes deterministic crypto
/// through the Rust ABI and retains CSPRNG + DPAPI locally; tests use a deterministic fake.
/// ReceiverSession owns only the frozen message ordering.
class ReceiverAuthenticator {
public:
    virtual ~ReceiverAuthenticator() = default;
    enum class CredentialState : std::uint8_t { missing, present, unavailable };

    virtual CredentialState load_credential(std::string_view peerId) = 0;
    virtual bool approve_enrollment(
        std::string_view peerId,
        std::string_view deviceName
    ) = 0;
    virtual std::optional<AuthChallenge> prepare_enrollment(
        std::string_view peerId,
        std::span<const std::uint8_t> peerEphemeralPublicKey
    ) = 0;
    virtual std::optional<AuthChallenge> generate_challenge(std::string_view peerId) = 0;
    virtual bool verify_peer(
        std::string_view peerId,
        std::span<const std::uint8_t> nonce,
        std::span<const std::uint8_t> proof
    ) = 0;
    virtual std::optional<std::array<std::uint8_t, SC_AUTH_PROOF_BYTES>> create_mutual_proof(
        std::string_view peerId,
        std::span<const std::uint8_t> peerNonce
    ) = 0;
    virtual std::optional<RustSecureRecordMaterial> record_material(
        std::string_view peerId
    ) = 0;
    virtual bool write_credential(std::string_view peerId) = 0;
    virtual void reset() noexcept = 0;
};

/// Transport-independent Windows sink session. It owns framing, control semantics and the
/// pre-auth media gate; WinSock, Media Foundation and D3D remain replaceable adapters.
///
/// Wireless authentication intentionally fails closed until a ReceiverAuthenticator is installed.
/// Loopback is the only exemption, matching the existing SC-AUTH-v1 contract.
class ReceiverSession {
public:
    ReceiverSession(
        std::string peerId,
        std::string deviceName,
        ReceiverCaps caps,
        bool loopbackPeer,
        std::uint64_t generation,
        std::uint64_t authorizedCapabilities,
        capability_intent_profile_v2_wire::CapabilityIntentProfileV2Axes
            capabilityIntentProductProfile,
        ReceiverSessionCallbacks callbacks,
        std::shared_ptr<ReceiverAuthenticator> authenticator = nullptr
    );
    ~ReceiverSession();

    /// The network owner serially calls ingest/handshake_timer_fired/transport_closed/close. UI and hook
    /// threads may only use the send_* methods, which read the atomic projected state.
    void ingest(std::span<const std::uint8_t> bytes);
    bool send_input(const InputEvent& event);
    bool send_input_reset(std::string reason);
    /// The phone control adapter binds its own completion to this exact FIFO item.
    /// Admission is synchronous. Run any completion or failure handling after admission.
    bool send_input_reset(std::string_view reason,
        const std::function<bool(std::vector<std::uint8_t>)>& admit);
    bool request_keyframe();
    bool complete_media_recovery(
        const ReceiverMediaRecoveryIdentity& identity,
        ReceiverMediaRecoveryStage stage
    );
#ifdef SUPERCONNECT_HAS_RUST_RECEIVER_PROGRESS
    [[nodiscard]] ReceiverProgressFeedbackResult publish_receiver_progress(
        std::uint64_t sessionGeneration,
        std::uint64_t decoderGeneration,
        const ScReceiverProgressSnapshotV1& snapshot,
        bool awaitingKeyframe
    );
#endif
    void handshake_timer_fired(ReceiverSessionTimerContext context);
    void transport_closed();
    void close();

    ReceiverSessionState state() const noexcept { return state_.load(); }
    bool records_active() const noexcept;
    const std::string& remote_peer_id() const noexcept { return remotePeerId_; }

private:
#ifdef SUPERCONNECT_HAS_RUST_SECURE_CONNECTION
    [[nodiscard]] ReceiverStagedRouteResult route_staged_frame(
        const RustSecureInboundFrame& frame
    );
    void stop_staged_ingress(ReceiverStagedIngressStop reason, ScStatus status);
#endif
    void handle_frame(const RustSecureInboundFrame& frame);
    void handle_control(
        std::span<const std::uint8_t> payload,
        const ScControlEnvelopeV1& envelope
    );
    void handle_hello(const ScSessionHelloWireV1& hello);
    void handle_auth(const ScAuthWireMessageV1& message);
    void handle_recovery_anchor(const ScControlEnvelopeV1& envelope);
#ifdef SUPERCONNECT_HAS_RUST_CAPABILITY
    void handle_capability(std::string_view json);
    void handle_capability_intent_profile_v2(std::string_view json);
    void handle_capability_intent_v2(std::string_view json);
    bool begin_capability(
        std::optional<std::uint16_t> version,
        std::optional<std::uint16_t> intentVersion,
        std::uint32_t projection
    );
    void apply_capability(const RustCapabilityEvent& event);
    void execute_capability_effects(const RustCapabilityEffectBatch& effects);
    void start_typed_capability(const RustCapabilityEvent& offer);
    void begin_capability_commit(std::uint64_t operation);
    void finish_capability_commit();
    void fail_capability(std::string reason);
    void begin_capability_intent_v2_if_ready();
    void start_capability_intent_v2(
        const capability_intent_v2_wire::CapabilityIntentV2WireMessage& offer
    );
    void apply_capability_intent_v2(
        const capability_intent_v2_wire::CapabilityIntentV2WireMessage& message
    );
    void execute_capability_intent_v2_effects(
        const RustCapabilityIntentEffectBatch& effects
    );
#endif
    void apply_event(
        std::uint32_t type,
        std::uint64_t operation = 0,
        std::uint64_t first = 0,
        std::uint64_t second = 0,
        std::uint64_t third = 0,
        bool flag = false
    );
    void apply_peer_hello(
        std::span<const std::uint8_t> identity,
        std::uint16_t authVersion,
        std::uint64_t peerEnrollmentKey
    );
#ifdef SUPERCONNECT_HAS_RUST_SESSION
    void execute_effects(const RustSecureConnectionEffectBatch& effects);
    void sync_projected_state();
#endif
    bool send_hello_ack(const AuthChallenge* challenge, std::uint64_t finalOperation = 0);
    bool send_control(std::string_view json, bool requireReady = false);
    void finish_outbound(const std::optional<std::string>& finalControl = std::nullopt);
    std::optional<std::vector<std::uint8_t>> seal_input_reset(std::string_view reason);
    bool send_final_ack(std::string json, std::uint64_t operation);
    std::optional<std::vector<std::uint8_t>> seal_frame(
        Channel channel,
        std::uint8_t flags,
        std::span<const std::uint8_t> payload
    );
    void transition(ReceiverSessionState next);
    void fail_transport(
        std::string reason,
        std::uint32_t controlErrorReason = SC_CONTROL_ERROR_REASON_PROTOCOL_ERROR_V1
    );
    void notify_fatal(std::uint32_t reason);
    std::uint64_t add_text_artifact(std::string value);
    std::uint64_t add_bytes_artifact(std::vector<std::uint8_t> value);
    std::uint64_t add_challenge_artifact(AuthChallenge value);
    std::uint64_t add_opaque_artifact();
    const std::string* text_artifact(std::uint64_t id) const;
    const std::vector<std::uint8_t>* bytes_artifact(std::uint64_t id) const;
    const AuthChallenge* challenge_artifact(std::uint64_t id) const;
    void remove_artifact(std::uint64_t id) noexcept;
    void clear_artifacts() noexcept;
    void cancel_active_handshake_timer() noexcept;

    enum class ArtifactKind : std::uint8_t { opaque, text, bytes, challenge };
    struct Artifact {
        ArtifactKind kind = ArtifactKind::opaque;
        std::string text;
        std::vector<std::uint8_t> bytes;
        AuthChallenge challenge;
    };

    std::string peerId_;
    std::string deviceName_;
    ReceiverCaps caps_;
    bool loopbackPeer_ = false;
    std::uint64_t generation_ = 0;
    std::uint64_t authorizedCapabilities_ = 0;
    capability_intent_profile_v2_wire::CapabilityIntentProfileV2Axes
        capabilityIntentProductProfile_{};
    ReceiverSessionCallbacks callbacks_;
    // Different producers share one stream. Reserve the complete seal-to-admission
    // interval. Never wait for transport completion or call the reducer inside it.
    std::mutex outboundMutex_;
    bool outboundClosed_ = false;
    std::shared_ptr<ReceiverAuthenticator> authenticator_;
    std::atomic<ReceiverSessionState> state_{ReceiverSessionState::waitingHello};
    std::string remotePeerId_;
    std::string remoteDeviceName_;
    std::uint64_t nextArtifact_ = 2;
    std::uint64_t lastInboundGeneration_ = 0;
    std::uint64_t handshakeTimer_ = 0;
    bool readyNotified_ = false;
    bool streamingNotified_ = false;
    bool receiverProgressBeginAttempted_ = false;
    bool closeRequested_ = false;
    std::string wireFailureOverride_;
    std::uint32_t wireFailureReason_ = SC_CONTROL_ERROR_REASON_PROTOCOL_ERROR_V1;
    std::unordered_map<std::uint64_t, Artifact> artifacts_;
    static constexpr std::size_t kMaxArtifacts = 32;
#ifdef SUPERCONNECT_HAS_RUST_SECURE_CONNECTION
    std::unique_ptr<RustSecureConnection> sessionCore_;
#elif defined(SUPERCONNECT_HAS_RUST_SESSION)
    std::unique_ptr<RustSession> sessionCore_;
#endif
#ifdef SUPERCONNECT_HAS_RUST_RECEIVER_PROGRESS
    std::unique_ptr<ReceiverProgressFeedbackPublisher> receiverProgressFeedback_;
#endif
#ifdef SUPERCONNECT_HAS_RUST_CAPABILITY
    std::unique_ptr<RustCapabilityNegotiation> capabilityCore_;
    std::unique_ptr<RustCapabilityIntentNegotiation> capabilityIntentCore_;
    std::optional<ReceiverCapabilityBinding> capabilityBinding_;
    std::optional<RustCapabilityEvent> pendingCapabilityEvent_;
    std::optional<std::uint16_t> peerCapabilityVersion_;
    std::optional<std::uint16_t> peerCapabilityIntentVersion_;
    std::optional<capability_intent_profile_v2_wire::CapabilityIntentProfileV2PeerAdvertisement>
        peerCapabilityIntentProfile_;
    std::optional<capability_intent_v2_wire::CapabilityIntentV2WireMessage>
        pendingCapabilityIntentOffer_;
    std::optional<capability_intent_v2_wire::CapabilityIntentV2WireMessage>
        acceptedCapabilityIntentOffer_;
    std::uint64_t capabilityOperation_ = 0;
    CapabilityProjection desiredProjection_ = CapabilityProjection::extend;
    CapabilityProjection legacyRequestedProjection_ = CapabilityProjection::extend;
    bool capabilityHelloObserved_ = false;
    bool capabilityFailed_ = false;
    bool capabilityBindingApplied_ = false;
    bool capabilityIntentProfileObserved_ = false;
    bool capabilityIntentProductProfileSent_ = false;
    bool capabilityIntentOfferObserved_ = false;
    bool capabilityIntentCommitObserved_ = false;
#endif
};

}  // namespace superconnect
