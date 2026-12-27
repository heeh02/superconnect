import SwiftUI
import SuperconnectDesignSystem

/// First-run permission checklist, shown inline from `DashboardView` while `!vm.hostReady`
/// and nothing is connected. It always exposes a non-permission escape action, including for
/// ad-hoc previews whose OS authorization actions are intentionally unavailable.
/// Screen Recording is required; Accessibility is intent-scoped to remote
/// control. Both statuses update live through the VM's
/// permission polling (`refreshPermissions`, every 2s) updates the authoritative preflight booleans
/// and their advisory identity diagnostics. Pure View: reads published state + reuses the existing
/// `requestPermissions()` / `regrantAccessibility()` actions. Touches no service.
struct OnboardingView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject var vm: AppViewModel
    let onDefer: () -> Void
    let onReturnToReceiver: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            header

            VStack(alignment: .leading, spacing: 12) {
                stepRow(
                    index: 1,
                    title: "屏幕录制",
                    detail: "用于把 Mac 画面投到设备。",
                    state: vm.permissionIdentityDiagnostics.screenRecording
                )
                stepRow(
                    index: 2,
                    title: "辅助功能（可选）",
                    detail: "仅在“允许控制 Mac”时需要；仅查看不会创建输入注入器。",
                    state: vm.permissionIdentityDiagnostics.accessibility
                )
            }

            PermissionIdentityNotice(diagnostics: vm.permissionIdentityDiagnostics)

            VStack(alignment: .leading, spacing: 8) {
                if vm.permissionStateUnknown {
                    Button("重新检查当前权限") { vm.refreshPermissions() }
                        .controlSize(.large)
                        .buttonStyle(.borderedProminent)
                } else if vm.canRequestHostPermissions {
                    Button(
                        vm.permissionIdentityDiagnostics.screenRecording == .granted
                            ? "授予辅助功能权限 / 打开系统设置"
                            : "授予屏幕录制权限 / 打开“录屏与系统录音”"
                    ) { vm.requestPermissions() }
                        .controlSize(.large)
                        .buttonStyle(.borderedProminent)
                }
                Text("请先完成屏幕录制，再按需授权辅助功能。若“录屏与系统录音”列表没有当前应用，请点“添加”并选择 \(vm.permissionIdentityDiagnostics.installedApplicationPath)；授权后完全退出并重开 App。")
                    .font(.caption).foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if vm.hostReady {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.seal.fill").foregroundStyle(.green)
                    Text(vm.inputPolicy == .remoteControl && !vm.accessibilityOK
                         ? "画面已就绪；选择仅查看即可连接，允许控制仍需辅助功能。"
                         : "当前协同方式所需权限已就绪。")
                        .font(.callout)
                    Spacer()
                }
                .transition(.opacity)
            }

            Divider()
            HStack(spacing: 10) {
                Button("稍后再说", action: onDefer)
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("source-onboarding-defer")
                if let onReturnToReceiver {
                    Button("返回\(MacReceiverExperienceCopy.text(.receiveScreen))", action: onReturnToReceiver)
                        .accessibilityIdentifier("source-onboarding-return-receiver")
                }
                Spacer()
            }
        }
        .padding(28)
        .frame(minWidth: 360, idealWidth: 460, maxWidth: 560)
        .background(SuperconnectTheme.canvas)
        .tint(SuperconnectTheme.accent)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: vm.hostReady)
    }

    private var header: some View {
        HStack(spacing: 14) {
            Image(systemName: "checklist").font(.system(size: 32)).foregroundStyle(.tint)
            VStack(alignment: .leading, spacing: 5) {
                Text("开始前，确认所需权限").font(.title2).fontWeight(.semibold)
                Text("权限随协同方式变化").font(.subheadline).foregroundStyle(.secondary)
            }
            Spacer()
        }
    }

    /// One numbered step: a circled index, title + caption, and a live ✓ / 待授权 trailing badge.
    private func stepRow(
        index: Int,
        title: String,
        detail: String,
        state: PermissionIdentityState
    ) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: state.isGranted ? "checkmark.circle.fill" : state == .unknown ? "questionmark.circle" : "\(index).circle")
                .font(.system(size: 22))
                .foregroundStyle(state.statusColor)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(title).fontWeight(.medium)
                    Spacer()
                    Text(state.statusText)
                        .font(.caption)
                        .foregroundStyle(state.statusColor)
                }
                Text(detail).font(.caption).foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

}
