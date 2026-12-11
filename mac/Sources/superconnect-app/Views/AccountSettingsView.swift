import SwiftUI
import SuperconnectDesignSystem

struct AccountSettingsView: View {
    @ObservedObject var vm: CommercialAccessViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var showingDeleteConfirmation = false

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Label("账户设置", systemImage: "person.crop.circle")
                .font(.title2.weight(.semibold))
            if vm.isRuntimeMode {
                Text("管理账号")
                    .font(.headline)
                Text("账号登录、恢复购买和删除操作由托管服务完成。本机不会伪造删除结果；点击后将在受信任页面继续。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 10) {
                    Button("打开管理账号") {
                        vm.manageRuntimeAccount()
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!vm.canRequestRuntimeIntent)
                    .accessibilityIdentifier("commercial-runtime-manage-account")

                    Button("退出登录") {
                        vm.signOutRuntime()
                    }
                    .buttonStyle(.bordered)
                    .disabled(!vm.canRequestRuntimeIntent)
                    .accessibilityIdentifier("commercial-runtime-sign-out")
                }
                Text("退出登录只撤销本机运行时会话与缓存授权，不会伪装成账号删除；删除完成仍以托管流程返回的版本化终态为准。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text("删除账号与授权数据")
                    .font(.headline)
                Text("删除会移除 Superconnect 账号、设备绑定和本机缓存授权。支付平台依法保留的交易记录不会被删除，也不会自动发起退款。删除完成后，本机将停止投屏并回到锁定状态；以后恢复购买需要重新验证付款并绑定设备。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                Button("删除账号与授权数据", role: .destructive) {
                    showingDeleteConfirmation = true
                }
                .disabled(!vm.canDeleteAccount)
                .accessibilityIdentifier("commercial-delete-account")

                if vm.isDeletingAccount {
                    ProgressView("正在删除账号与授权数据…")
                        .font(.caption)
                } else if vm.accountDeletionFailed {
                    Text("删除未完成，账号和本机授权仍保持有效；请稍后重试。")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }

            HStack {
                Spacer()
                Button("关闭") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(28)
        .frame(width: 480)
        .background(SuperconnectTheme.canvas)
        .confirmationDialog(
            "确认删除账号与授权数据？",
            isPresented: $showingDeleteConfirmation,
            titleVisibility: .visible
        ) {
            Button("删除账号与授权数据", role: .destructive) {
                vm.deleteAccount()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("此操作会解除所有设备绑定并清除本机授权缓存，且不能恢复旧设备绑定。")
        }
        .onChange(of: vm.state) { _, state in
            if state == .locked { dismiss() }
        }
    }
}
