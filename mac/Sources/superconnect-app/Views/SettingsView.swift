import SwiftUI
import SuperconnectDesignSystem

/// Product settings are a navigation destination, not a second runtime owner. The view only
/// projects existing permission, account, pairing and build facts and calls the existing owners.
struct SettingsView: View {
    @ObservedObject var vm: AppViewModel
    @ObservedObject var commercialAccess: CommercialAccessViewModel
    @State private var helpExpanded = false
    @State private var confirmScreenReset = false
    @State private var confirmAccessibilityReset = false
    @State private var showingAccountSettings = false

    private var version: String {
        let info = Bundle.main.infoDictionary ?? [:]
        let value = info["CFBundleShortVersionString"] as? String ?? "未知"
        let build = info["CFBundleVersion"] as? String ?? "未知"
        return "\(value) (\(build))"
    }

    private var channel: String {
        #if SC_INTERNAL_ROOT_TEST_ACCESS
        return "private · internal-root"
        #else
        return "stable · Standard"
        #endif
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                header
                permissionsCard
                accountCard
                aboutCard
            }
            .frame(maxWidth: 820, alignment: .topLeading)
            .padding(28)
            .frame(maxWidth: .infinity, alignment: .top)
        }
        .background(SuperconnectTheme.canvas)
        .groupBoxStyle(SuperconnectCardStyle())
        .sheet(isPresented: $showingAccountSettings) {
            AccountSettingsView(vm: commercialAccess)
        }
        .confirmationDialog(
            "重置屏幕录制权限？",
            isPresented: $confirmScreenReset,
            titleVisibility: .visible
        ) {
            Button("撤销并重新请求屏幕录制", role: .destructive) {
                vm.regrantScreenRecording()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("这会撤销当前应用身份的系统授权，并重新打开系统确认。仅在当前路径 \(vm.permissionIdentityDiagnostics.installedApplicationPath) 已显示授权、但实际采集仍失败时使用。")
        }
        .confirmationDialog(
            "重置辅助功能权限？",
            isPresented: $confirmAccessibilityReset,
            titleVisibility: .visible
        ) {
            Button("撤销并重新请求辅助功能", role: .destructive) {
                vm.regrantAccessibility()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("这会撤销当前应用身份的辅助功能授权，并重新打开系统确认。仅在控制已明确同意、但输入注入实际失效时使用。")
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("设置", systemImage: "gearshape")
                .font(.title2.weight(.semibold))
            Text("账号、权限、配对与版本信息分开管理；设置页面不会启动投屏或接收监听。")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }

    private var permissionsCard: some View {
        GroupBox("本机权限") {
            VStack(alignment: .leading, spacing: 10) {
                permissionRow("屏幕录制", vm.permissionIdentityDiagnostics.screenRecording)
                permissionRow("辅助功能（仅允许控制时需要）", vm.permissionIdentityDiagnostics.accessibility)
                PermissionIdentityNotice(diagnostics: vm.permissionIdentityDiagnostics)
                HStack(spacing: 10) {
                    Button("重新检查") { vm.refreshPermissions() }
                        .controlSize(.small)
                    if vm.canRequestHostPermissions {
                        Button("打开所需系统设置") { vm.requestPermissions() }
                            .controlSize(.small)
                    }
                }
                DisclosureGroup("连接帮助与高级权限修复", isExpanded: $helpExpanded) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("当前应用路径：\(vm.permissionIdentityDiagnostics.installedApplicationPath)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                        Text("如果外部诊断无法确认权限，不代表权限已拒绝。先从当前应用重新检查；只有实际授权与动作结果矛盾时，才使用下列末级重置。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Button("重置屏幕录制并重新授权") { confirmScreenReset = true }
                            .controlSize(.small)
                            .disabled(vm.permissionIdentityDiagnostics.screenRecording == .unknown)
                        Button("重置辅助功能并重新授权") { confirmAccessibilityReset = true }
                            .controlSize(.small)
                            .disabled(vm.permissionIdentityDiagnostics.accessibility == .unknown)
                    }
                    .padding(.top, 6)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(8)
        }
    }

    @ViewBuilder
    private var accountCard: some View {
        GroupBox("账号与授权") {
            VStack(alignment: .leading, spacing: 8) {
                #if SC_INTERNAL_ROOT_TEST_ACCESS
                Label("内部测试访问", systemImage: "wrench.and.screwdriver")
                    .foregroundStyle(SuperconnectTheme.accent)
                Text("此 root 包使用隔离的内部测试投影，不是购买、许可证或 Standard 账号。购买、删除账号和付款入口已隐藏。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                #else
                Text(vm.commercialAccessAuthorized ? "当前授权：\(vm.commercialGrantLabel)" : "尚未激活")
                if commercialAccess.canDeleteAccount || commercialAccess.isRuntimeMode {
                    Button("打开账户设置") { showingAccountSettings = true }
                        .controlSize(.small)
                }
                #endif
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(8)
        }
    }

    private var aboutCard: some View {
        GroupBox("关于与更新") {
            VStack(alignment: .leading, spacing: 8) {
                infoRow("版本", version)
                infoRow("渠道", channel)
                infoRow("Bundle", Bundle.main.bundleIdentifier ?? "未知")
                Text("此测试版本暂不支持在线更新；如需更新，请使用受控的内部安装包并重新确认版本。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button("检查更新") {}
                    .controlSize(.small)
                    .disabled(true)
                    .help("线上更新尚未接入此构建")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(8)
        }
    }

    private func permissionRow(_ label: String, _ state: PermissionIdentityState) -> some View {
        HStack(spacing: 8) {
            Image(systemName: state.isGranted ? "checkmark.circle.fill" : state == .unknown ? "questionmark.circle" : "exclamationmark.triangle.fill")
                .foregroundStyle(state.statusColor)
            Text(label)
            Spacer()
            Text(state.statusText)
                .foregroundStyle(state.statusColor)
        }
    }

    private func infoRow(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label).foregroundStyle(.secondary)
            Spacer()
            Text(value).textSelection(.enabled)
        }
    }
}
