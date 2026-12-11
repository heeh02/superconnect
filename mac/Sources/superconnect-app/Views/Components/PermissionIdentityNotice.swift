import SwiftUI

extension PermissionIdentityState {
    var statusText: String {
        switch self {
        case .granted: return "已授权"
        case .denied: return "待授权"
        case .unknown: return "暂时无法确认"
        case .temporaryPreviewIdentity: return "临时预览签名"
        }
    }

    var statusColor: Color {
        switch self {
        case .granted: return .green
        case .denied: return .secondary
        case .unknown: return .orange
        case .temporaryPreviewIdentity: return .orange
        }
    }
}

/// Shared explanation for a denied Apple preflight result produced by an ad-hoc preview identity.
/// This view is deliberately informational: it has no permission/reset/System Settings action.
struct PermissionIdentityNotice: View {
    let diagnostics: PermissionIdentityDiagnostics

    var body: some View {
        if diagnostics.hasTemporaryPreviewDenial {
            VStack(alignment: .leading, spacing: 4) {
                Label("临时预览签名，与正式应用授权分离", systemImage: "signature")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.orange)
                Text("这不代表正式包的授权丢失。要验证已授权状态，请运行 \(diagnostics.installedApplicationPath)。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } else if diagnostics.hasUnknownPermissionState {
            VStack(alignment: .leading, spacing: 4) {
                Label("暂时无法确认当前应用的系统权限", systemImage: "questionmark.circle")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.orange)
                Text("请从当前应用重新检查；不要把外部诊断进程的未确认结果当成“未授权”。当前路径：\(diagnostics.installedApplicationPath)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } else if diagnostics.identityUnverified {
            VStack(alignment: .leading, spacing: 4) {
                Label("当前应用签名身份未能确认", systemImage: "questionmark.circle")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.orange)
                Text("权限探测结果仍来自当前应用；请确认你运行的是安装路径中的正式版本：\(diagnostics.installedApplicationPath)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
