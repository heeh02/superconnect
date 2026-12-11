#include "media/receiver_progress_driver.hpp"
#include "media/receiver_progress_feedback.hpp"

#include <atomic>
#include <cstdlib>
#include <iostream>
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

struct Harness {
    std::atomic<std::uint64_t> now{100};
    std::vector<ReceiverProgressProjection> projections;

    ReceiverProgressDriverCallbacks callbacks() {
        return {
            .projectionChanged = [this](const ReceiverProgressProjection& value) {
                if (!projections.empty()) {
                    require(value.revision > projections.back().revision,
                            "projection revisions must strictly increase");
                }
                projections.push_back(value);
            },
        };
    }

    ReceiverProgressDriver::Clock clock() {
        return [this] { return now.fetch_add(10); };
    }
};

void stages_are_real_breakpoints_and_present_is_not_inferred() {
    Harness harness;
    ReceiverProgressDriver driver(harness.callbacks(), harness.clock());
    require(driver.available(), "linked Rust receiver progress must be available");
    require(driver.begin(7), "first generation begins");

    auto value = driver.snapshot();
    require(value && value->phase == SC_RECEIVER_PROGRESS_PHASE_AWAITING_ANCHOR,
            "new generation awaits a decoded anchor");

    driver.receiver_complete(7, 101, true);
    value = driver.snapshot();
    require(value && value->stage_counts[0] == 1
            && value->bottleneck_stage == SC_RECEIVER_PROGRESS_BOTTLENECK_DECODER_SUBMIT,
            "validated complete AU stops at decoder admission");

    driver.decoder_submit(7, 101);
    value = driver.snapshot();
    require(value && value->stage_counts[1] == 1
            && value->bottleneck_stage == SC_RECEIVER_PROGRESS_BOTTLENECK_DECODER_OUTPUT,
            "accepted input sample advances only to decoder output");

    driver.decoder_output(7, 101);
    value = driver.snapshot();
    require(value && value->phase == SC_RECEIVER_PROGRESS_PHASE_ACTIVE
            && value->stage_counts[2] == 1
            && value->bottleneck_stage == SC_RECEIVER_PROGRESS_BOTTLENECK_RENDER_CALLED,
            "anchor activates only when the decoder emits its output sample");

    driver.observation_ended(7, 101);
    value = driver.snapshot();
    require(value && value->in_flight_frames == 1
            && value->stage_counts[3] == 0
            && value->ignored_counts[SC_RECEIVER_PROGRESS_IGNORE_OUT_OF_ORDER - 1] == 1,
            "observation cannot end before the real D3D render breakpoint");

    driver.render_called(7, 101);
    value = driver.snapshot();
    require(value && value->stage_counts[3] == 1
            && value->stage_counts[4] == 0
            && value->bottleneck_stage == SC_RECEIVER_PROGRESS_BOTTLENECK_PRESENTED,
            "D3D submission must not be promoted to panel presentation");
    driver.observation_ended(7, 101);
    value = driver.snapshot();
    require(value && value->stage_counts[4] == 0
            && value->tracked_frames == 0 && value->in_flight_frames == 0
            && value->bottleneck_stage == SC_RECEIVER_PROGRESS_BOTTLENECK_NONE,
            "unobservable scan-out ends bounded tracking without a Presented fact");
}

void unobservable_presentation_remains_bounded_beyond_core_capacity() {
    Harness harness;
    ReceiverProgressDriver driver(harness.callbacks(), harness.clock());
    require(driver.begin(40), "bounded observation generation begins");
    for (std::uint64_t source = 1; source <= 96; ++source) {
        driver.receiver_complete(40, source, source == 1);
        driver.decoder_submit(40, source);
        driver.decoder_output(40, source);
        driver.render_called(40, source);
        driver.observation_ended(40, source);
    }
    const auto value = driver.snapshot();
    require(value && value->phase == SC_RECEIVER_PROGRESS_PHASE_ACTIVE,
            "decoded anchor remains active after observation retirement");
    require(value && value->stage_counts[0] == 96
            && value->stage_counts[1] == 96
            && value->stage_counts[2] == 96
            && value->stage_counts[3] == 96
            && value->stage_counts[4] == 0,
            "more than 64 frames retain exact real-stage counts without fake presentation");
    require(value && value->latest_source_frame_ids[3] == 96
            && value->tracked_frames == 0 && value->in_flight_frames == 0
            && value->bottleneck_stage == SC_RECEIVER_PROGRESS_BOTTLENECK_NONE,
            "latest rendered source identity remains visible after bounded retirement");
}

void stale_callbacks_cannot_cross_reset_or_fatal_generation() {
    Harness harness;
    ReceiverProgressDriver driver(harness.callbacks(), harness.clock());
    require(driver.begin(20), "generation 20 begins");
    driver.receiver_complete(20, 1, true);
    driver.decoder_submit(20, 1);
    driver.fatal(20, ReceiverMediaFatalReason::decoder);

    auto value = driver.snapshot();
    require(value && value->phase == SC_RECEIVER_PROGRESS_PHASE_FATAL
            && value->fatal_reason == SC_RECEIVER_PROGRESS_FATAL_DECODER,
            "fatal decoder state is latched");
    driver.decoder_output(20, 1);
    require(driver.snapshot()->stage_counts[2] == 0,
            "fatal generation rejects late decoder output");

    require(driver.begin(21), "new decoder generation resets fatal state");
    value = driver.snapshot();
    require(value && value->phase == SC_RECEIVER_PROGRESS_PHASE_AWAITING_ANCHOR
            && value->session_generation == 21,
            "reset creates an isolated awaiting-anchor generation");
    driver.decoder_output(20, 1);
    driver.receiver_complete(21, 2, true);
    driver.decoder_submit(21, 2);
    driver.decoder_output(21, 2);
    value = driver.snapshot();
    require(value && value->phase == SC_RECEIVER_PROGRESS_PHASE_ACTIVE
            && value->latest_source_frame_ids[2] == 2,
            "only matching-generation anchor output can reactivate");
}

void recovery_requires_a_new_anchor_output() {
    Harness harness;
    ReceiverProgressDriver driver(harness.callbacks(), harness.clock());
    require(driver.begin(30), "recovery test generation begins");
    driver.receiver_complete(30, 10, true);
    driver.decoder_submit(30, 10);
    driver.decoder_output(30, 10);
    driver.recovery_started(30);

    driver.receiver_complete(30, 11, false);
    driver.decoder_submit(30, 11);
    auto value = driver.snapshot();
    require(value && value->phase == SC_RECEIVER_PROGRESS_PHASE_RECOVERING
            && value->stage_counts[1] == 1,
            "non-anchor frame cannot escape recovery");

    driver.receiver_complete(30, 12, true);
    driver.decoder_submit(30, 12);
    driver.decoder_output(30, 12);
    value = driver.snapshot();
    require(value && value->phase == SC_RECEIVER_PROGRESS_PHASE_ACTIVE
            && value->latest_source_frame_ids[2] == 12,
            "fresh anchor decoder output ends recovery");
}

void invalid_generation_fails_closed_before_core_creation() {
    Harness harness;
    ReceiverProgressDriver driver(harness.callbacks(), harness.clock());
    require(!driver.begin(0), "zero generation is rejected");
    require(!driver.snapshot().has_value(), "invalid begin creates no handle");
}

ScReceiverProgressSnapshotV1 feedback_snapshot(
    std::uint64_t decoderGeneration,
    std::uint64_t base = 0
) {
    ScReceiverProgressSnapshotV1 value{};
    value.api_version = SC_API_VERSION_V1;
    value.struct_size = sizeof(value);
    value.phase = SC_RECEIVER_PROGRESS_PHASE_ACTIVE;
    value.session_generation = decoderGeneration;
    value.stage_counts[0] = base + 4;
    value.stage_counts[1] = base + 3;
    value.stage_counts[2] = base + 2;
    value.stage_counts[3] = base + 1;
    value.latest_source_frame_ids[0] = base + 1004;
    value.latest_source_frame_ids[1] = base + 1003;
    value.latest_source_frame_ids[2] = base + 1002;
    value.latest_source_frame_ids[3] = base + 1001;
    return value;
}

void feedback_uses_the_existing_mac_control_schema_exactly() {
    std::uint64_t nowMs = 100;
    std::vector<std::string> sent;
    ReceiverProgressFeedbackPublisher publisher(
        {.sendReliableControl = [&sent](std::string json) {
            sent.push_back(std::move(json));
            return true;
        }},
        [&nowMs] { return nowMs; }
    );
    require(publisher.begin(21), "nonzero UInt32 session generation begins feedback");
    require(publisher.publish(21, 9, feedback_snapshot(9), false)
                == ReceiverProgressFeedbackResult::sent,
            "first streaming snapshot is sent immediately");
    require(sent.size() == 1, "one reliable CONTROL payload is emitted");
    require(sent.front() ==
        "{\"type\":\"receiver_progress\",\"schemaVersion\":1,"
        "\"sessionGeneration\":21,\"decoderGeneration\":9,"
        "\"receiverComplete\":4,\"decoderSubmitted\":3,"
        "\"decoderOutput\":2,\"renderCalled\":1,"
        "\"lastReceiverCompleteFrameId\":1004,"
        "\"lastDecoderSubmittedFrameId\":1003,"
        "\"lastDecoderOutputFrameId\":1002,"
        "\"lastRenderCalledFrameId\":1001,"
        "\"awaitingKeyframe\":false}",
        "Windows feedback exactly matches the Mac/Harmony schema v1 fields");
}

void feedback_rejects_stale_generation_and_throttles_without_a_timer() {
    std::uint64_t nowMs = 1'000;
    std::size_t sends = 0;
    ReceiverProgressFeedbackPublisher publisher(
        {.sendReliableControl = [&sends](std::string) {
            ++sends;
            return true;
        }},
        [&nowMs] { return nowMs; }
    );
    require(publisher.begin(7), "feedback session begins");
    require(publisher.publish(7, 30, feedback_snapshot(30), true)
                == ReceiverProgressFeedbackResult::sent,
            "first decoder generation publishes");
    nowMs += 999;
    require(publisher.publish(7, 30, feedback_snapshot(30, 1), true)
                == ReceiverProgressFeedbackResult::throttled,
            "same decoder generation is limited to approximately one hertz");
    require(publisher.publish(6, 30, feedback_snapshot(30, 2), true)
                == ReceiverProgressFeedbackResult::staleGeneration,
            "stale session generation is rejected");
    require(publisher.publish(7, 29, feedback_snapshot(29, 3), true)
                == ReceiverProgressFeedbackResult::staleGeneration,
            "stale decoder generation is rejected");
    require(sends == 1, "throttled and stale snapshots never reach transport");

    require(publisher.publish(7, 31, feedback_snapshot(31, 4), false)
                == ReceiverProgressFeedbackResult::sent,
            "new decoder generation resets the coalescing window");
    require(sends == 2, "new decoder generation publishes immediately");
}

void feedback_resets_on_fatal_and_disconnect() {
    std::uint64_t nowMs = 10;
    std::size_t sends = 0;
    ReceiverProgressFeedbackPublisher publisher(
        {.sendReliableControl = [&sends](std::string) {
            ++sends;
            return true;
        }},
        [&nowMs] { return nowMs; }
    );
    require(publisher.begin(8), "feedback session begins");
    require(publisher.publish(8, 40, feedback_snapshot(40), false)
                == ReceiverProgressFeedbackResult::sent,
            "healthy generation publishes");
    auto fatal = feedback_snapshot(40);
    fatal.phase = SC_RECEIVER_PROGRESS_PHASE_FATAL;
    require(publisher.publish(8, 40, fatal, true)
                == ReceiverProgressFeedbackResult::fatalReset,
            "fatal core snapshot resets the decoder publication window");
    nowMs += 2'000;
    require(publisher.publish(8, 40, feedback_snapshot(40, 5), false)
                == ReceiverProgressFeedbackResult::staleGeneration,
            "late callbacks from the fatal decoder cannot publish");
    require(publisher.publish(8, 41, feedback_snapshot(41, 6), true)
                == ReceiverProgressFeedbackResult::sent,
            "replacement decoder generation can publish immediately");
    publisher.disconnect(8);
    nowMs += 2'000;
    require(publisher.publish(8, 41, feedback_snapshot(41, 7), false)
                == ReceiverProgressFeedbackResult::inactive,
            "disconnect clears the single session owner");
    require(sends == 2, "fatal and disconnected snapshots are never sent");
}

void feedback_send_failure_is_nonfatal_and_json_is_fail_closed() {
    std::uint64_t nowMs = 100;
    std::size_t attempts = 0;
    ReceiverProgressFeedbackPublisher publisher(
        {.sendReliableControl = [&attempts](std::string) {
            ++attempts;
            return false;
        }},
        [&nowMs] { return nowMs; }
    );
    require(publisher.begin(9), "failure test session begins");
    require(publisher.publish(9, 50, feedback_snapshot(50), false)
                == ReceiverProgressFeedbackResult::sendFailed,
            "transport rejection is reported without changing media state");
    nowMs += 1;
    require(publisher.publish(9, 50, feedback_snapshot(50, 1), false)
                == ReceiverProgressFeedbackResult::throttled,
            "send failure does not create a per-frame retry storm");
    require(attempts == 1, "failed transport is attempted only once per interval");

    auto unsafe = feedback_snapshot(50);
    unsafe.stage_counts[0] = 9'007'199'254'740'992ULL;
    nowMs += 1'000;
    require(publisher.publish(9, 50, unsafe, false)
                == ReceiverProgressFeedbackResult::invalidSnapshot,
            "integers outside the exact JSON range fail closed");
    require(attempts == 1, "invalid JSON-compatible snapshot never reaches transport");

    ReceiverProgressFeedbackPublisher invalidSession(
        {.sendReliableControl = [](std::string) { return true; }}
    );
    require(!invalidSession.begin(0), "zero session generation fails closed");
    require(!invalidSession.begin(
                static_cast<std::uint64_t>(UINT32_MAX) + 1ULL),
            "Mac-incompatible session generation fails closed");
}

}  // namespace

int main() {
    require(sc_windows_receiver_progress_active_marker_v1() == 1,
            "Windows links the active typed Rust receiver-progress adapter");
    stages_are_real_breakpoints_and_present_is_not_inferred();
    unobservable_presentation_remains_bounded_beyond_core_capacity();
    stale_callbacks_cannot_cross_reset_or_fatal_generation();
    recovery_requires_a_new_anchor_output();
    invalid_generation_fails_closed_before_core_creation();
    feedback_uses_the_existing_mac_control_schema_exactly();
    feedback_rejects_stale_generation_and_throttles_without_a_timer();
    feedback_resets_on_fatal_and_disconnect();
    feedback_send_failure_is_nonfatal_and_json_is_fail_closed();
    std::cout << "Windows active Rust receiver progress tests passed\n";
    return 0;
}
