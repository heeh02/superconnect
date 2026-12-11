import SwiftUI
import SuperconnectDesignSystem

/// Direct website acquisition and email-account activation for the one Standard binary family.
/// The view only drives the activation view model; it cannot mint a grant or unlock casting.
struct CommercialAccessView: View {
    @ObservedObject var vm: CommercialAccessViewModel
    private let offerings = CommercialOfferingPresentation.current
    @State private var showingAccountSettings = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                hero
                HStack(alignment: .top, spacing: 14) {
                    ForEach(offerings) { offering in
                        offeringCard(offering)
                    }
                }
                activationForm
                restoreNotice
            }
            .frame(maxWidth: 980, alignment: .leading)
            .padding(32)
        }
        .background(SuperconnectTheme.canvas)
        .accessibilityIdentifier("commercial-access-locked")
        .onDisappear { vm.activationViewDidDisappear() }
        .sheet(isPresented: $showingAccountSettings) {
            AccountSettingsView(vm: vm)
        }
    }

    private var hero: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Superconnect 正式版", systemImage: "macbook.and.ipad")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(SuperconnectTheme.accent)
            Text("让每块屏幕自由连接")
                .font(.system(size: 32, weight: .bold, design: .rounded))
            Text(vm.isRuntimeMode
                 ? "由托管页面完成登录、恢复购买和账号管理；只有服务端签发设备绑定授权后，才能开始投屏。"
                 : "官网一次性支付后，用邮箱验证码证明账号控制权；只有服务端验证付款并签发设备绑定授权后，才能开始投屏。")
                .font(.title3)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                if vm.isRuntimeMode {
                    Button("登录并激活") { vm.ensureRuntimeAccess() }
                        .buttonStyle(.borderedProminent)
                        .disabled(!vm.canRequestRuntimeIntent)
                        .accessibilityIdentifier("commercial-runtime-ensure")
                    Button("管理账号") { vm.manageRuntimeAccount() }
                        .buttonStyle(.bordered)
                        .disabled(!vm.canRequestRuntimeIntent)
                        .accessibilityIdentifier("commercial-runtime-manage")
                } else {
                    Button("验证邮箱后打开官网购买") { vm.openCheckout() }
                        .buttonStyle(.borderedProminent)
                        .disabled(!vm.canOpenCheckout)
                        .accessibilityIdentifier("commercial-open-checkout")
                    if vm.checkoutURL == nil {
                        Text("当前构建未配置生产官网入口，应用保持锁定。")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    } else if !vm.canOpenCheckout {
                        Text("请先用购买/激活邮箱完成验证码验证。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                if vm.isRuntimeMode || vm.canDeleteAccount {
                    Button {
                        showingAccountSettings = true
                    } label: {
                        Label("账户设置", systemImage: "person.crop.circle")
                    }
                    .accessibilityIdentifier("commercial-account-settings")
                }
            }
        }
    }

    private func offeringCard(_ offering: CommercialOfferingPresentation) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                Text(offering.title).font(.headline)
                Spacer(minLength: 8)
                Text(offering.price).font(.title2.bold()).foregroundStyle(offering.tint)
            }
            Text(offering.summary)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Divider()
            ForEach(offering.features, id: \.self) { feature in
                Label(feature, systemImage: "checkmark.circle.fill")
                    .font(.callout)
                    .foregroundStyle(.primary)
                    .labelStyle(.titleAndIcon)
            }
            Spacer(minLength: 4)
            if offering.opensRuntimeCheckout {
                Button(vm.isRuntimeMode ? "登录并激活" : offering.actionTitle) {
                    if vm.isRuntimeMode {
                        vm.ensureRuntimeAccess()
                    } else {
                        vm.openCheckout()
                    }
                }
                    .buttonStyle(.borderedProminent)
                    .tint(offering.tint)
                    .disabled(vm.isRuntimeMode ? !vm.canRequestRuntimeIntent : !vm.canOpenCheckout)
            } else {
                Button(offering.actionTitle) {}
                    .buttonStyle(.bordered)
                    .disabled(true)
                    .accessibilityIdentifier("commercial-independent-service-unconfigured")
            }
            Text(offering.availability)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(18)
        .frame(maxWidth: .infinity, minHeight: 310, alignment: .topLeading)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(SuperconnectTheme.sidebar)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(offering.tint.opacity(0.28), lineWidth: offering.emphasized ? 2 : 1)
        )
    }

    @ViewBuilder
    private var activationForm: some View {
        if vm.isRuntimeMode {
            runtimeActivationForm
        } else {
            legacyActivationForm
        }
    }

    private var runtimeActivationForm: some View {
        GroupBox("托管授权") {
            VStack(alignment: .leading, spacing: 10) {
                Text("登录、激活和恢复购买都由受信任托管页面及服务端完成；本机只接收已验证的设备授权。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 10) {
                    Button("登录并激活") { vm.ensureRuntimeAccess() }
                        .buttonStyle(.borderedProminent)
                        .disabled(!vm.canRequestRuntimeIntent)
                        .accessibilityIdentifier("commercial-runtime-ensure-form")
                    Button("恢复购买") { vm.restoreRuntimeAccess() }
                        .buttonStyle(.bordered)
                        .disabled(!vm.canRequestRuntimeIntent)
                        .accessibilityIdentifier("commercial-runtime-restore")
                    Button("管理账号") { vm.manageRuntimeAccount() }
                        .buttonStyle(.bordered)
                        .disabled(!vm.canRequestRuntimeIntent)
                        .accessibilityIdentifier("commercial-runtime-manage-form")
                }
                Text(stateDescription)
                    .font(.caption)
                    .foregroundStyle(stateTone)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(8)
        }
    }

    private var legacyActivationForm: some View {
        GroupBox("邮箱激活") {
            VStack(alignment: .leading, spacing: 10) {
                TextField("购买/激活邮箱", text: $vm.email)
                    .textFieldStyle(.roundedBorder)
                    .textContentType(.emailAddress)
                    .disabled(vm.isAuthorized)
                    .accessibilityIdentifier("commercial-email")
                HStack(spacing: 10) {
                    SecureField("六位验证码", text: $vm.code)
                        .textFieldStyle(.roundedBorder)
                        .textContentType(.oneTimeCode)
                        .disabled(vm.isAuthorized)
                        .accessibilityIdentifier("commercial-code")
                    Button("发送验证码") { vm.requestEmailCode() }
                        .disabled(!vm.canRequestEmailCode)
                        .accessibilityIdentifier("commercial-request-code")
                }
                HStack(spacing: 10) {
                    Button("验证邮箱") { vm.verifyEmailCode() }
                        .buttonStyle(.borderedProminent)
                        .disabled(!vm.canVerifyEmailCode)
                        .accessibilityIdentifier("commercial-verify")
                    if vm.state == .accountAuthenticated {
                        Button("打开付款页") { vm.openCheckout() }
                            .disabled(!vm.canOpenCheckout)
                            .accessibilityIdentifier("commercial-open-checkout-after-email")
                        Button("恢复已购") { vm.restorePurchasedAccess() }
                            .disabled(!vm.canRestorePurchasedAccess)
                            .accessibilityIdentifier("commercial-restore-purchased")
                    }
                    if vm.state != .locked && !vm.isAuthorized {
                        Button("取消", role: .cancel) { vm.cancel() }
                    }
                }
                Text(stateDescription)
                    .font(.caption)
                    .foregroundStyle(stateTone)
                    .fixedSize(horizontal: false, vertical: true)
                Text("验证码只证明账号控制权，不是许可证；验证码成功后仍须服务端验证官网付款、设备注册并返回签名授权。")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(8)
        }
    }

    private var stateDescription: String {
        switch vm.state {
        case .locked: return "尚未激活。"
        case .requestingEmailCode: return "正在请求验证码…"
        case .awaitingEmailCode: return "验证码已发送，请输入六位验证码。"
        case .accountAuthenticated: return "邮箱会话已建立；可打开付款页，或恢复已有购买。"
        case .verifying: return "正在验证官网付款…"
        case .enrolling: return "正在绑定本机设备…"
        case .refreshing: return "正在获取设备绑定授权…"
        case .authorized: return "授权已生效。"
        case .deletingAccount: return "正在删除账号与授权数据…"
        case .failed: return "激活失败，应用保持锁定；请检查输入或稍后重试。"
        }
    }

    private var stateTone: Color {
        switch vm.state {
        case .authorized: return .green
        case .failed: return .orange
        default: return .secondary
        }
    }

    private var restoreNotice: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "arrow.clockwise.circle")
                .font(.title2)
                .foregroundStyle(SuperconnectTheme.accent)
            VStack(alignment: .leading, spacing: 4) {
                Text("已经购买？").font(.headline)
                Text(vm.isRuntimeMode
                     ? "点击“恢复购买”进入托管流程；服务端验证付款、设备绑定和签名授权后才会解锁。¥666 是独立需求评估服务，不会解锁应用。"
                     : "使用购买时的邮箱请求验证码；恢复同样经过服务端付款、设备绑定和签名授权校验。¥666 是独立需求评估服务，不会解锁应用。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(16)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(SuperconnectTheme.sidebar)
        )
    }
}

struct CommercialOfferingPresentation: Identifiable {
    let id: String
    let title: String
    let price: String
    let summary: String
    let features: [String]
    let actionTitle: String
    let availability: String
    let opensRuntimeCheckout: Bool
    let tint: Color
    let emphasized: Bool

    static let current = [
        Self(
            id: "supporter-6",
            title: "支持档",
            price: "¥28",
            summary: "官网一次性支持档；服务端验证后启用基础投屏、低延迟和主显示器能力。",
            features: ["低延迟视频通道", "跟手本地墨迹", "Mac 主显示器", "优先反馈入口"],
            actionTitle: "打开官网购买",
            availability: "官网直付，服务端验单后激活",
            opensRuntimeCheckout: true,
            tint: SuperconnectTheme.accent,
            emphasized: true
        ),
        Self(
            id: "all-device-66",
            title: "全设备互联",
            price: "¥68",
            summary: "官网一次性全设备授权；仅解锁已有签名真机证据的跨设备方向。",
            features: ["自由切换收发角色", "多设备编排", "跨平台互投", "继承全部 ¥28 能力"],
            actionTitle: "打开官网购买",
            availability: "官网直付，方向证据与服务端验单共同决定",
            opensRuntimeCheckout: true,
            tint: .orange,
            emphasized: false
        ),
        Self(
            id: "custom-request-666",
            title: "自提需求",
            price: "¥666",
            summary: "一次需求可行性评估；可行且接受后进入优先开发队列，不承诺必然实现。",
            features: ["一项需求评估", "可行时优先排期", "独立服务条款", "不改变 App 权益"],
            actionTitle: "访问需求服务",
            availability: "独立服务入口未配置，不会打开运行时付款页",
            opensRuntimeCheckout: false,
            tint: .purple,
            emphasized: false
        ),
    ]
}
