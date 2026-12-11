import SwiftUI
import SuperconnectDesignSystem

/// Read-only per-device session inspector. Every value comes from the projection model; this view
/// has no binding or action capable of changing connection, transport, entitlement or media policy.
struct CollaborationSessionInspectorView: View {
    let model: CollaborationSessionInspectorViewModel

    var body: some View {
        GroupBox("协同会话") {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: phaseIcon)
                        .foregroundStyle(phaseColor)
                    Text(model.phase.title)
                        .font(.headline)
                    Spacer(minLength: 8)
                    Text("当前瓶颈：\(model.bottleneck.title)")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(.primary.opacity(0.055), in: Capsule())
                }

                Text(model.summary)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)

                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: 118, maximum: 210), spacing: 8)],
                    alignment: .leading,
                    spacing: 8
                ) {
                    ForEach(model.stages, id: \.stage) { stage in
                        stageCard(stage)
                    }
                }

                Divider()
                Text("远端阶段只采用 receiver_progress 与锚点确认；Mac 本地编码和本地发送处理不算远端收到。渲染调用也不等于屏幕已扫描呈现。")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(8)
        }
    }

    private func stageCard(_ stage: CollaborationStagePresentation) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 5) {
                Image(systemName: stage.confirmed ? "checkmark.circle.fill" : "circle.dotted")
                    .font(.caption)
                    .foregroundStyle(stage.confirmed ? SuperconnectTheme.success : .secondary)
                Text(stage.stage.title)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Text(stage.value)
                .font(.callout.monospacedDigit().weight(.medium))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
        .padding(9)
        .background(.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 10))
    }

    private var phaseIcon: String {
        switch model.phase {
        case .playing: return "play.circle.fill"
        case .recovering: return "arrow.triangle.2.circlepath.circle.fill"
        case .reliableFallback: return "shield.lefthalf.filled"
        case .receiverFeedbackStale: return "waveform.slash"
        case .failed, .blocked: return "exclamationmark.circle.fill"
        case .needsPermission: return "lock.circle.fill"
        case .idle: return "circle"
        case .connecting, .authenticating, .preparingAnchor: return "circle.dotted"
        }
    }

    private var phaseColor: Color {
        switch model.phase {
        case .playing: return SuperconnectTheme.success
        case .recovering, .receiverFeedbackStale, .preparingAnchor, .connecting, .authenticating:
            return SuperconnectTheme.waiting
        case .failed: return .red
        case .blocked, .needsPermission: return .orange
        case .reliableFallback, .idle: return .secondary
        }
    }
}
