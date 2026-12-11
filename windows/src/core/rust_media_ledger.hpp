#pragma once

#include "superconnect_media_ledger.h"

#include <cstdint>

namespace superconnect {

/// Typed Windows owner for encoded access-unit completion and generation accounting.
class RustMediaLedger final {
public:
    RustMediaLedger(
        std::uint64_t streamGeneration,
        std::uint64_t firstToken = 1,
        std::uint32_t maxPending = 1
    ) noexcept;
    ~RustMediaLedger();

    RustMediaLedger(const RustMediaLedger&) = delete;
    RustMediaLedger& operator=(const RustMediaLedger&) = delete;

    [[nodiscard]] bool available() const noexcept;
    [[nodiscard]] ScStatus record_encoded(
        std::uint64_t generation,
        std::uint64_t sourceFrameId,
        std::uint64_t encodedBytes,
        std::uint64_t encodedAt,
        std::uint64_t& token,
        bool& accepted
    ) noexcept;
    [[nodiscard]] ScStatus record_terminal(
        std::uint64_t generation,
        std::uint64_t token,
        std::uint32_t terminal,
        std::uint32_t dropReason = 0
    ) noexcept;
    [[nodiscard]] ScStatus advance_generation(
        std::uint64_t generation, std::uint32_t change
    ) noexcept;
    [[nodiscard]] ScStatus snapshot(ScMediaLedgerSnapshotV1& output) const noexcept;
    void close() noexcept;

private:
    ScMediaLedgerV1* handle_ = nullptr;
};

}  // namespace superconnect
