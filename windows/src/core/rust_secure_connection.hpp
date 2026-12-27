#pragma once

#include "core/rust_session.hpp"
#include "superconnect_secure_connection.h"

#include <algorithm>
#include <array>
#include <cstddef>
#include <cstdint>
#include <mutex>
#include <optional>
#include <string_view>
#include <span>
#include <vector>

extern "C" std::uint32_t sc_windows_secure_connection_active_marker_v1(void);

namespace superconnect {

struct RustSecureRecordMaterial {
    std::array<std::uint8_t, 32> pairSecret{};
    std::array<std::uint8_t, 32> responderChallenge{};
    std::array<std::uint8_t, 32> initiatorChallenge{};

    void zeroize() noexcept;
};

struct RustSecureInboundFrame {
    std::uint8_t channel = 0;
    std::uint8_t flags = 0;
    std::uint64_t inboundGeneration = 0;
    std::vector<std::uint8_t> payload;
    std::optional<ScControlEnvelopeV1> control;
    // Fixed stage label only. Never retain peer data in diagnostic messages.
    std::string_view ingressStage = "none";

    void zeroize() noexcept {
        std::fill(payload.begin(), payload.end(), std::uint8_t{0});
        channel = 0;
        flags = 0;
        inboundGeneration = 0;
        control.reset();
        ingressStage = "none";
    }
};

/// Minimal injectable seam for the one-frame-at-a-time Core ingress contract. The wrapper may
/// expose one consumed view per call; only ReceiverSession decides when an empty push advances
/// coalesced bytes across a completed platform state transition.
class SecureConnectionIngressRuntime {
public:
    virtual ~SecureConnectionIngressRuntime() = default;
    [[nodiscard]] virtual ScStatus push_stage(
        std::span<const std::uint8_t> bytes,
        RustSecureInboundFrame& output
    ) noexcept = 0;
    virtual void close() noexcept = 0;
};

struct RustSecureConnectionEffectBatch {
    std::array<ScSessionEffectV1, SC_SESSION_MAX_EFFECTS_V1> session{};
    std::size_t sessionCount = 0;
    std::optional<std::uint64_t> prepareRecordOperation;
    std::optional<std::uint64_t> activateRecordOperation;
    bool disposeRecords = false;
};

/** Thin serial RAII owner over the canonical combined Session + Record + Frame + CONTROL ABI. */
class RustSecureConnection final : public SecureConnectionIngressRuntime {
public:
    RustSecureConnection(
        std::uint64_t generation,
        std::uint64_t firstOperation,
        std::uint64_t localEnrollmentKey,
        std::uint32_t origin,
        std::span<const std::uint8_t> localIdentity,
        std::uint32_t side = SC_SESSION_SIDE_RESPONDER,
        std::uint32_t mediaRole = SC_SESSION_MEDIA_ROLE_RECEIVER
    );
    ~RustSecureConnection();

    RustSecureConnection(const RustSecureConnection&) = delete;
    RustSecureConnection& operator=(const RustSecureConnection&) = delete;

    [[nodiscard]] bool available() const noexcept;
    [[nodiscard]] ScStatus apply(
        const RustSessionEvent& event,
        RustSecureConnectionEffectBatch& output
    ) noexcept;
    /// Applies a fully populated canonical Session event for initiator-only events that the
    /// legacy receiver convenience decoder does not expose.
    [[nodiscard]] ScStatus apply_raw(
        const ScSessionEventV1& event,
        RustSecureConnectionEffectBatch& output
    ) noexcept;
    [[nodiscard]] ScStatus observe_record_version(
        std::uint16_t version,
        RustSecureConnectionEffectBatch& output
    ) noexcept;
    [[nodiscard]] ScStatus record_material_prepared(
        std::uint64_t operation,
        const RustSecureRecordMaterial* material,
        RustSecureConnectionEffectBatch& output
    ) noexcept;
    [[nodiscard]] ScStatus records_activated(
        std::uint64_t operation,
        bool success,
        RustSecureConnectionEffectBatch& output
    ) noexcept;
    [[nodiscard]] ScStatus drain_pending(
        RustSecureConnectionEffectBatch& output
    ) noexcept;
    [[nodiscard]] ScStatus snapshot(ScSecureConnectionSnapshotV1& output) const noexcept;
    [[nodiscard]] ScStatus seal_frame(
        std::uint8_t channel,
        std::uint8_t flags,
        std::span<const std::uint8_t> payload,
        std::vector<std::uint8_t>& output
    ) noexcept;
    [[nodiscard]] ScStatus push_stage(
        std::span<const std::uint8_t> bytes,
        RustSecureInboundFrame& output
    ) noexcept override;
    void close() noexcept override;

private:
    [[nodiscard]] ScStatus drain(RustSecureConnectionEffectBatch& output) noexcept;

    // The C API requires one serial owner. Cover complete ABI operations, including
    // effect draining, size query + write, and the lifetime of each borrowed view.
    // No routing, queue admission or external callback executes under this lock.
    mutable std::mutex operationMutex_;
    ScSecureConnectionV1* handle_ = nullptr;
    std::uint64_t generation_ = 0;
};

}  // namespace superconnect
