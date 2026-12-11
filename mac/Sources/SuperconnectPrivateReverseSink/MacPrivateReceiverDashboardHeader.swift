import SwiftUI
import SuperconnectDesignSystem

struct MacPrivateReceiverDashboardHeader: View {
    let projection: MacPrivateReceiverDashboardProjection
    let layoutMode: MacPrivateReceiverDashboardLayoutMode

    var body: some View {
        Group {
            switch layoutMode {
            case .split:
                HStack(alignment: .center, spacing: 16) {
                    identity
                    Spacer(minLength: 16)
                    statusPill
                }
            case .stacked:
                VStack(alignment: .leading, spacing: 12) {
                    identity
                    statusPill
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var identity: some View {
        HStack(alignment: .center, spacing: 13) {
            Image(systemName: "macbook.and.ipad")
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(SuperconnectTheme.accent)
                .frame(width: 42, height: 42)
                .background(
                    SuperconnectTheme.accent.opacity(0.09),
                    in: RoundedRectangle(cornerRadius: 13, style: .continuous)
                )

            VStack(alignment: .leading, spacing: 3) {
                Text("接收协同")
                    .font(.system(size: SuperconnectTheme.headingSize, weight: .semibold))
                    .foregroundStyle(.primary)
                Text("在这台 Mac 上接收并查看另一台设备的画面")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var statusPill: some View {
        HStack(spacing: 7) {
            Circle()
                .fill(projection.tone.dashboardColor)
                .frame(width: 7, height: 7)
            Text(projection.stageTitle)
                .lineLimit(1)
        }
        .font(.caption.weight(.semibold))
        .foregroundStyle(projection.tone.dashboardColor)
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(projection.tone.dashboardColor.opacity(0.09), in: Capsule())
        .overlay { Capsule().stroke(projection.tone.dashboardColor.opacity(0.2), lineWidth: 1) }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("接收状态：\(projection.stageTitle)")
    }
}
