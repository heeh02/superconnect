#if SC_MAC_PRIVATE_RECEIVER
import SwiftUI
import SuperconnectPrivateReverseSink

extension MacPrivateReceiverCompactMirrorView {
    var detailsPanel: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("连接详情")
                .font(.caption.weight(.semibold))
            Text("阶段 \(snapshot.phase.rawValue) · 会话 \(model.presentation.connection.sessionGeneration.map(String.init) ?? "未提供")")
            Text("流 \(model.presentation.connection.streamEpoch.map(String.init) ?? "未提供") · \(Int(snapshot.videoWidth))×\(Int(snapshot.videoHeight))")
            Text("接收 \(model.presentation.progress.receiverComplete.displayText) · 解码输出 \(model.presentation.progress.decoderOutput.displayText)")
            if let detail = model.presentation.detail, !detail.isEmpty {
                Text(detail)
            }
        }
        .font(.caption2)
        .foregroundStyle(.white.opacity(0.82))
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16)
        .padding(.bottom, 10)
        .background(.black.opacity(0.62))
        .accessibilityIdentifier("receiver-details-panel")
    }
}
#endif
