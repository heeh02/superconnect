import SwiftUI
import SuperconnectDesignSystem

struct MacPrivateReceiverEvidenceColumn: View {
    let projection: MacPrivateReceiverDashboardProjection

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            MacPrivateReceiverEvidenceCard(
                section: projection.connectionSection,
                icon: "link"
            )
            MacPrivateReceiverEvidenceCard(
                section: projection.progressSection,
                icon: "waveform.path.ecg"
            )
            presentedEvidenceNotice
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    private var presentedEvidenceNotice: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: projection.hasPresentedEvidence ? "checkmark.seal.fill" : "info.circle")
                .foregroundStyle(
                    projection.hasPresentedEvidence ? SuperconnectTheme.success : SuperconnectTheme.neutral
                )
                .font(.system(size: 14, weight: .semibold))
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 3) {
                Text(projection.hasPresentedEvidence ? "屏幕呈现已验证" : "屏幕呈现尚未验证")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.primary)
                Text(
                    projection.hasPresentedEvidence
                        ? "系统级回执已由运行时提供。"
                        : "渲染调用不等于已经显示；不会用 0 或推测值代替证据。"
                )
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(SuperconnectTheme.sidebar.opacity(0.7), in: RoundedRectangle(cornerRadius: 13))
    }
}

private struct MacPrivateReceiverEvidenceCard: View {
    let section: MacPrivateReceiverDashboardSectionProjection
    let icon: String

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .foregroundStyle(SuperconnectTheme.accent)
                    .frame(width: 18)
                Text(section.title)
                    .font(.subheadline.weight(.semibold))
                Spacer(minLength: 8)
                availabilityBadge
            }

            if section.observedRows.isEmpty {
                emptyState
            } else {
                rows
                if section.unavailableCount > 0 {
                    Label(
                        "另有 \(section.unavailableCount) 项尚未提供证据",
                        systemImage: "minus.circle"
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(
            SuperconnectTheme.surface,
            in: RoundedRectangle(cornerRadius: SuperconnectTheme.radius, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: SuperconnectTheme.radius, style: .continuous)
                .stroke(SuperconnectTheme.outline.opacity(0.72), lineWidth: 1)
        }
        .shadow(color: Color.black.opacity(0.025), radius: 8, y: 2)
    }

    private var availabilityBadge: some View {
        Text(availabilityText)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(availabilityColor)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(availabilityColor.opacity(0.09), in: Capsule())
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(section.emptyTitle)
                .font(.callout.weight(.medium))
                .foregroundStyle(.primary)
            Text(section.emptyDetail)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 2)
    }

    private var rows: some View {
        VStack(spacing: 0) {
            ForEach(Array(section.observedRows.enumerated()), id: \.element.id) { index, row in
                if index != 0 { Divider().opacity(0.65) }
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text(row.label)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 8)
                    Text(row.value)
                        .font(.callout.monospacedDigit().weight(.medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .padding(.vertical, 7)
            }
        }
    }

    private var availabilityText: String {
        switch section.availability {
        case .unavailable: "等待数据"
        case .partial: "部分可用"
        case .complete: "已验证"
        }
    }

    private var availabilityColor: Color {
        switch section.availability {
        case .unavailable: SuperconnectTheme.neutral
        case .partial: SuperconnectTheme.waiting
        case .complete: SuperconnectTheme.success
        }
    }
}
