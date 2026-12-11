#include "presentation/receiver_session_inspector.hpp"

#include <chrono>
#include <cstdlib>
#include <iostream>
#include <optional>
#include <string_view>

namespace {

using namespace superconnect;

void require(bool condition, const char* message) {
    if (!condition) {
        std::cerr << "FAIL: " << message << '\n';
        std::exit(1);
    }
}

ReceiverPresentationSnapshot presentation(std::uint64_t generation) {
    ReceiverPresentationSnapshot value;
    value.generation = generation;
    value.phase = ReceiverPhase::streaming;
    value.detail = ReceiverPresentationDetail::streaming;
    value.mediaBottleneck = ReceiverPresentationBottleneck::decoderOutput;
    return value;
}

ReceiverSessionInspectorEvidence evidence(
    std::uint64_t sessionGeneration,
    std::uint64_t decoderGeneration
) {
    ReceiverSessionInspectorEvidence value;
    value.sessionGeneration = sessionGeneration;
    value.progress.struct_size = sizeof(value.progress);
    value.progress.api_version = SC_API_VERSION_V1;
    value.progress.phase = SC_RECEIVER_PROGRESS_PHASE_ACTIVE;
    value.progress.bottleneck_stage = SC_RECEIVER_PROGRESS_BOTTLENECK_DECODER_OUTPUT;
    value.progress.session_generation = decoderGeneration;
    value.progress.stage_counts[0] = 41;
    value.progress.stage_counts[1] = 40;
    value.progress.stage_counts[2] = 39;
    value.progress.stage_counts[3] = 38;
    value.progress.stage_counts[4] = 999;
    return value;
}

void projects_only_matching_typed_evidence() {
    const auto current = presentation(7);
    const auto active = receiver_session_inspector_snapshot(current, evidence(7, 19));
    const auto copy = receiver_session_inspector_copy(active);
    require(active.evidenceAvailable && active.decoderGeneration == 19,
            "matching session and decoder evidence is visible");
    require(active.receiverComplete == 41 && active.decoderSubmitted == 40
            && active.decoderOutput == 39 && active.renderCalled == 38,
            "real core stage counters are projected without inference");
    require(active.presented == 0,
            "Windows never promotes render or DXGI Present to scan-out evidence");
    require(std::wstring_view(copy.presented) == L"未提供 / 0",
            "unavailable Presented evidence is explicit in UI copy");
    require(std::wstring_view(copy.bottleneck).find(L"解码输出")
                != std::wstring_view::npos,
            "the typed core bottleneck is rendered without parsing status text");

    const auto stale = receiver_session_inspector_snapshot(current, evidence(6, 18));
    require(!stale.evidenceAvailable && stale.receiverComplete == 0,
            "a replaced session cannot inherit old decoder counters");
    const auto missing = receiver_session_inspector_snapshot(current, std::nullopt);
    require(!missing.evidenceAvailable
            && std::wstring_view(receiver_session_inspector_copy(missing).evidence)
                == L"等待接收端证据",
            "missing evidence stays visibly unconfirmed");
}

void rejects_malformed_core_snapshots() {
    const auto current = presentation(9);
    auto malformed = evidence(9, 20);
    malformed.progress.struct_size = 0;
    require(!receiver_session_inspector_snapshot(current, malformed).evidenceAvailable,
            "wrong ABI size fails closed");
    malformed = evidence(9, 20);
    malformed.progress.bottleneck_stage = 99;
    require(!receiver_session_inspector_snapshot(current, malformed).evidenceAvailable,
            "unknown typed bottleneck fails closed");
    malformed = evidence(9, 0);
    require(!receiver_session_inspector_snapshot(current, malformed).evidenceAvailable,
            "zero decoder generation is not evidence");
}

void cadence_is_monotonic_and_never_exceeds_four_hertz() {
    using namespace std::chrono_literals;
    ReceiverSessionInspectorCadence cadence;
    const auto start = ReceiverSessionInspectorCadence::TimePoint{} + 10s;
    require(cadence.ready(start), "first evidence paints immediately");
    cadence.did_publish(start);
    require(!cadence.ready(start + 249ms)
            && cadence.remaining_milliseconds(start + 249ms) == 1,
            "updates inside the 250 ms budget are coalesced");
    require(cadence.ready(start + 250ms)
            && cadence.remaining_milliseconds(start + 250ms) == 0,
            "the next paint is admitted at exactly four hertz");
    cadence.did_publish(start + 250ms);
    require(!cadence.ready(start + 100ms)
            && cadence.remaining_milliseconds(start + 100ms) == 250,
            "a defensive clock regression cannot create a repaint burst");
    cadence.reset();
    require(cadence.ready(start), "a closed window leaves no cadence state behind");
}

}  // namespace

int main() {
    projects_only_matching_typed_evidence();
    rejects_malformed_core_snapshots();
    cadence_is_monotonic_and_never_exceeds_four_hertz();
    std::cout << "ok: Windows session inspector is typed, read-only and paced\n";
}
