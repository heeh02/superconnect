#pragma once

#include "superconnect_capability.h"
#include "superconnect_capability_intent_v2.h"
#include "superconnect_core.h"

#include <array>
#include <cstddef>
#include <cstdint>

#if defined(_WIN32)
#define SC_WINDOWS_CAPABILITY_EXPORT __declspec(dllexport)
#else
#define SC_WINDOWS_CAPABILITY_EXPORT
#endif

extern "C" std::uint32_t sc_windows_capability_active_marker_v1(void);
extern "C" SC_WINDOWS_CAPABILITY_EXPORT std::uint32_t
sc_windows_capability_intent_v2_active_marker_v2(void);
extern "C" SC_WINDOWS_CAPABILITY_EXPORT std::uint32_t
sc_windows_core_abi_active_marker_v1(void);

namespace superconnect {

struct RustCapabilityEvent {
    std::uint8_t type = 0;
    std::uint64_t generation = 0;
    std::uint64_t capabilities = 0;
    std::uint16_t negotiationVersion = 0;
    bool hasNegotiationVersion = false;
    std::uint8_t offererRole = 0;
    std::uint8_t selectorRole = 0;
    std::uint8_t projection = 0;
    std::uint8_t transport = 0;
};

struct RustCapabilityEffectBatch {
    std::array<ScCapabilityEffectV1, SC_CAPABILITY_MAX_EFFECTS_V1> values{};
    std::size_t count = 0;
};

struct RustCapabilityIntentEvent {
    std::uint8_t type = 0;
    std::uint64_t generation = 0;
    std::uint16_t negotiationVersion = 0;
    bool hasNegotiationVersion = false;
    std::uint8_t offererRole = 0;
    std::uint8_t selectorRole = 0;
    std::uint8_t projection = 0;
    std::uint8_t transport = 0;
    std::uint8_t localRole = 0;
    std::uint8_t sourceTopology = 0;
    std::uint8_t sinkPresentation = 0;
    std::uint8_t inputPolicy = 0;
    std::uint8_t transportPreference = 0;
    std::uint8_t topology = 0;
};

struct RustCapabilityIntentEffectBatch {
    std::array<ScCapabilityIntentEffectV2, SC_CAPABILITY_INTENT_MAX_EFFECTS_V2> values{};
    std::size_t count = 0;
};

/// Single-owner, serial adapter over ScCapabilityNegotiation. It copies every
/// fixed-width event/effect and retains no platform pointer, JSON or product object.
class RustCapabilityNegotiation final {
public:
    RustCapabilityNegotiation(
        std::uint64_t generation,
        std::uint64_t authorizedCapabilities,
        std::uint8_t side,
        std::uint8_t localRole,
        std::uint8_t desiredPeerRole,
        std::uint8_t projection
    );
    ~RustCapabilityNegotiation();

    RustCapabilityNegotiation(const RustCapabilityNegotiation&) = delete;
    RustCapabilityNegotiation& operator=(const RustCapabilityNegotiation&) = delete;
    RustCapabilityNegotiation(RustCapabilityNegotiation&& other) noexcept;
    RustCapabilityNegotiation& operator=(RustCapabilityNegotiation&& other) noexcept;

    [[nodiscard]] bool available() const noexcept;
    [[nodiscard]] ScStatus apply(
        const RustCapabilityEvent& event,
        RustCapabilityEffectBatch& output
    ) noexcept;
    [[nodiscard]] ScStatus snapshot(ScCapabilitySnapshotV1& output) const noexcept;
    void close() noexcept;

private:
    ScCapabilityNegotiationV1* handle_ = nullptr;
};

/// Active Windows adapter over ScCapabilityIntentNegotiationV2. Profiles and
/// exact six-axis intent are copied into the Rust ABI; no JSON or product object
/// crosses this boundary.
class RustCapabilityIntentNegotiation final {
public:
    RustCapabilityIntentNegotiation(
        std::uint64_t generation,
        std::uint64_t productCapabilities,
        std::uint64_t peerCapabilities,
        std::uint8_t side,
        std::uint8_t desiredPeerRole,
        std::uint8_t localRole,
        std::uint8_t sourceTopology,
        std::uint8_t sinkPresentation,
        std::uint8_t inputPolicy,
        std::uint8_t transportPreference,
        std::uint8_t topology
    );
    ~RustCapabilityIntentNegotiation();

    RustCapabilityIntentNegotiation(const RustCapabilityIntentNegotiation&) = delete;
    RustCapabilityIntentNegotiation& operator=(const RustCapabilityIntentNegotiation&) = delete;
    RustCapabilityIntentNegotiation(RustCapabilityIntentNegotiation&& other) noexcept;
    RustCapabilityIntentNegotiation& operator=(RustCapabilityIntentNegotiation&& other) noexcept;

    [[nodiscard]] bool available() const noexcept;
    [[nodiscard]] ScStatus apply(
        const RustCapabilityIntentEvent& event,
        RustCapabilityIntentEffectBatch& output
    ) noexcept;
    [[nodiscard]] ScStatus snapshot(ScCapabilityIntentSnapshotV2& output) const noexcept;
    void close() noexcept;

private:
    ScCapabilityIntentNegotiationV2* handle_ = nullptr;
};

}  // namespace superconnect
