import SwiftUI
import Foundation

/// Optional, collapsed-by-default disclosure — the read-only live stream stats, shown only while
/// connected. The bitrate *control* lives in the always-visible 「画质」 box (DeviceDetailView); this
/// just reports the bitrate the stream is actually using.
struct AdvancedPanel: View {
    let telemetry: SessionTelemetry

    var body: some View {
        DisclosureGroup("高级信息") {
            VStack(spacing: 4) {
                row("分辨率", telemetry.resolution)
                row("编码", telemetry.codec)
                row("帧率", telemetry.fps > 0 ? "\(telemetry.fps) fps" : "—")
                row("实际码率", telemetry.actualMbps > 0 ? "\(telemetry.actualMbps) Mbps" : "—")
                row("网络往返", telemetry.rttMs > 0 ? "\(telemetry.rttMs) ms" : "—")
                row("采集队列 P50/P95/P99",
                    latencyTriplet(telemetry.captureQueueP50Ms,
                                   telemetry.captureQueueP95Ms,
                                   telemetry.captureQueueP99Ms))
                row("采集队列最大", latency(telemetry.captureQueueMaxMs))
                row("编码 P50/P95/P99",
                    latencyTriplet(telemetry.encodeP50Ms,
                                   telemetry.encodeP95Ms,
                                   telemetry.encodeP99Ms))
                row("编码最大", latency(telemetry.encodeMaxMs))
                row("本地发送处理 P50/P95",
                    sendPair(telemetry.localSendProcessP50Ms, telemetry.localSendProcessP95Ms))
                row("本地发送处理最大", latency(telemetry.localSendProcessMaxMs))
                row("发送闸占用", telemetry.sendGateHeld ? "是" : "否")
                row("编码前丢弃", "\(telemetry.droppedBeforeEncode)")
                row("编码器丢弃", "\(telemetry.droppedByEncoder)")
                row("编码进行中", "\(telemetry.encodeInFlight)")
                row("接收完整/解码提交",
                    stagePair(telemetry.receiverCompleteFPS, telemetry.decoderSubmitFPS))
                row("解码输出/渲染调用",
                    stagePair(telemetry.decoderOutputFPS, telemetry.renderCalledFPS))
                row("接收帧身份",
                    frameIdentity(telemetry.lastReceiverCompleteFrameId,
                                  telemetry.lastDecoderSubmittedFrameId,
                                  telemetry.lastDecoderOutputFrameId,
                                  telemetry.lastRenderCalledFrameId))
                row("接收代际",
                    telemetry.receiverSessionGeneration > 0
                        ? "S\(telemetry.receiverSessionGeneration) / D\(telemetry.decoderGeneration)"
                        : "—")
                row("等待键帧", telemetry.receiverAwaitingKeyframe ? "是" : "否")
            }
            .padding(.top, 4)
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }

    private func row(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label)
            Spacer()
            Text(value).foregroundStyle(.primary)
        }
    }

    private func latency(_ ms: Double) -> String {
        ms > 0 ? String(format: "%.1f ms", ms) : "—"
    }

    private func latencyTriplet(_ p50: Double, _ p95: Double, _ p99: Double) -> String {
        guard p50 > 0 || p95 > 0 || p99 > 0 else { return "—" }
        return String(format: "%.1f / %.1f / %.1f ms", p50, p95, p99)
    }

    private func sendPair(_ p50: Double, _ p95: Double) -> String {
        guard p50 > 0 || p95 > 0 else { return "—" }
        return String(format: "%.1f / %.1f ms", p50, p95)
    }

    private func stagePair(_ first: Int, _ second: Int) -> String {
        guard first > 0 || second > 0 else { return "—" }
        return "\(first) / \(second) fps"
    }

    private func frameIdentity(_ complete: UInt32, _ submit: UInt32, _ output: UInt32, _ render: UInt32) -> String {
        guard complete > 0 || submit > 0 || output > 0 || render > 0 else { return "—" }
        return "\(complete) / \(submit) / \(output) / \(render)"
    }
}
