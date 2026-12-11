#include "presentation/receiver_session_inspector.hpp"

#include <chrono>

namespace superconnect {
namespace {

bool valid_progress(const ReceiverSessionInspectorEvidence& evidence) noexcept {
    const auto& value = evidence.progress;
    if (evidence.sessionGeneration == 0
        || value.struct_size != sizeof(ScReceiverProgressSnapshotV1)
        || value.api_version != SC_API_VERSION_V1
        || value.session_generation == 0
        || value.phase < SC_RECEIVER_PROGRESS_PHASE_AWAITING_ANCHOR
        || value.phase > SC_RECEIVER_PROGRESS_PHASE_FATAL
        || value.bottleneck_stage > SC_RECEIVER_PROGRESS_BOTTLENECK_FATAL
        || value.fatal_reason > SC_RECEIVER_PROGRESS_FATAL_INTERNAL) {
        return false;
    }
    return value.phase == SC_RECEIVER_PROGRESS_PHASE_FATAL
        ? value.fatal_reason != 0
            && value.bottleneck_stage == SC_RECEIVER_PROGRESS_BOTTLENECK_FATAL
        : value.fatal_reason == 0;
}

const wchar_t* phase_copy(ReceiverPhase phase) noexcept {
    switch (phase) {
    case ReceiverPhase::idle: return L"接收器启动中";
    case ReceiverPhase::listening: return L"等待设备";
    case ReceiverPhase::authenticating: return L"身份验证中";
    case ReceiverPhase::awaitingApproval: return L"等待本机允许";
    case ReceiverPhase::preparingMedia: return L"准备媒体链路";
    case ReceiverPhase::awaitingAnchor: return L"等待可靠锚点";
    case ReceiverPhase::streaming: return L"投屏中";
    case ReceiverPhase::recovering: return L"自动恢复中";
    case ReceiverPhase::degraded: return L"降级运行";
    case ReceiverPhase::failed: return L"接收失败";
    }
    return L"未连接";
}

const wchar_t* action_copy(ReceiverPresentationDetail detail) noexcept {
    switch (detail) {
    case ReceiverPresentationDetail::startingListener:
        return L"自动启动接收监听";
    case ReceiverPresentationDetail::readyForConnection:
        return L"自动等待可信设备";
    case ReceiverPresentationDetail::listenerRetry:
        return L"按退避策略自动重试监听";
    case ReceiverPresentationDetail::authenticating:
    case ReceiverPresentationDetail::negotiatingCapabilities:
    case ReceiverPresentationDetail::preparingMedia:
        return L"自动继续建立可信会话";
    case ReceiverPresentationDetail::awaitingApproval:
        return L"无自动动作 · 等待本机确认";
    case ReceiverPresentationDetail::approvalRejected:
        return L"自动恢复设备监听";
    case ReceiverPresentationDetail::awaitingAnchor:
        return L"自动等待可靠锚点";
    case ReceiverPresentationDetail::streaming:
        return L"自动保持实时接收链路";
    case ReceiverPresentationDetail::recoveringMedia:
        return L"自动请求锚点并清理过期帧";
    case ReceiverPresentationDetail::softwareVideoPath:
        return L"自动保留可用画面路径";
    case ReceiverPresentationDetail::inputFailure:
        return L"自动释放远端输入";
    case ReceiverPresentationDetail::listenerFailure:
    case ReceiverPresentationDetail::sessionFailure:
    case ReceiverPresentationDetail::mediaFailure:
        return L"无自动动作 · 等待重新启动";
    }
    return L"当前无自动动作";
}

const wchar_t* bottleneck_copy(ReceiverPresentationBottleneck bottleneck) noexcept {
    switch (bottleneck) {
    case ReceiverPresentationBottleneck::none:
        return L"已观测链路暂无瓶颈";
    case ReceiverPresentationBottleneck::awaitingAnchor:
        return L"首瓶颈：等待可靠锚点";
    case ReceiverPresentationBottleneck::decoderSubmit:
        return L"首瓶颈：解码提交";
    case ReceiverPresentationBottleneck::decoderOutput:
        return L"首瓶颈：解码输出";
    case ReceiverPresentationBottleneck::renderCalled:
        return L"首瓶颈：渲染调用";
    case ReceiverPresentationBottleneck::presented:
        return L"首瓶颈：屏幕呈现证据未提供";
    case ReceiverPresentationBottleneck::fatal:
        return L"首异常：接收端致命错误";
    }
    return L"等待接收端证据";
}

}  // namespace

ReceiverSessionInspectorSnapshot receiver_session_inspector_snapshot(
    const ReceiverPresentationSnapshot& presentation,
    const std::optional<ReceiverSessionInspectorEvidence>& evidence
) noexcept {
    ReceiverSessionInspectorSnapshot result;
    result.phase = presentation.phase;
    result.detail = presentation.detail;
    result.bottleneck = presentation.mediaBottleneck;
    if (!evidence || presentation.generation == 0
        || evidence->sessionGeneration != presentation.generation
        || !valid_progress(*evidence)) {
        return result;
    }
    const auto& progress = evidence->progress;
    result.evidenceAvailable = true;
    result.decoderGeneration = progress.session_generation;
    result.bottleneck = static_cast<ReceiverPresentationBottleneck>(
        progress.bottleneck_stage
    );
    result.receiverComplete = progress.stage_counts[0];
    result.decoderSubmitted = progress.stage_counts[1];
    result.decoderOutput = progress.stage_counts[2];
    result.renderCalled = progress.stage_counts[3];
    // Current Windows has no trustworthy per-frame scan-out callback. Even a malformed caller
    // cannot promote a render/Present count into product evidence through this projection.
    result.presented = 0;
    return result;
}

ReceiverSessionInspectorCopy receiver_session_inspector_copy(
    const ReceiverSessionInspectorSnapshot& snapshot
) noexcept {
    ReceiverSessionInspectorCopy result;
    result.phase = phase_copy(snapshot.phase);
    result.automaticAction = action_copy(snapshot.detail);
    result.evidence = snapshot.evidenceAvailable
        ? L"实时接收端证据 · 计数为进程累计" : L"等待接收端证据";
    result.bottleneck = snapshot.evidenceAvailable
        ? bottleneck_copy(snapshot.bottleneck) : L"等待接收端证据";
    result.presented = L"未提供 / 0";
    return result;
}

bool ReceiverSessionInspectorCadence::ready(TimePoint now) const noexcept {
    if (!hasPublished_) return true;
    if (now < lastPublished_) return false;
    return now - lastPublished_ >= minimumInterval;
}

std::uint32_t ReceiverSessionInspectorCadence::remaining_milliseconds(
    TimePoint now
) const noexcept {
    if (!hasPublished_ || ready(now)) return 0;
    if (now < lastPublished_) {
        return static_cast<std::uint32_t>(minimumInterval.count());
    }
    const auto remaining = minimumInterval - (now - lastPublished_);
    const auto micros = std::chrono::duration_cast<std::chrono::microseconds>(remaining).count();
    return static_cast<std::uint32_t>((micros + 999) / 1000);
}

void ReceiverSessionInspectorCadence::did_publish(TimePoint now) noexcept {
    lastPublished_ = now;
    hasPublished_ = true;
}

void ReceiverSessionInspectorCadence::reset() noexcept {
    lastPublished_ = {};
    hasPublished_ = false;
}

}  // namespace superconnect
