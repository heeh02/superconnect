import UIKit

@MainActor
final class IPadCommercialLockedView: UIView {
    private weak var access: IPadCommercialAccessGate?
    private let storeStatus = UILabel()
    private let activationStatus = UILabel()
    private let emailField = UITextField()
    private let codeField = UITextField()
    private let requestCodeButton = UIButton(type: .system)
    private let verifyCodeButton = UIButton(type: .system)
    private let cancelActivationButton = UIButton(type: .system)
    private let supporterButton = UIButton(type: .system)
    private let allDeviceButton = UIButton(type: .system)
    private let restoreButton = UIButton(type: .system)

    init(access: IPadCommercialAccessGate) {
        self.access = access
        super.init(frame: .zero)
        backgroundColor = .systemBackground
        let title = UILabel()
        title.text = "选择 Superconnect 正式权益"
        title.font = .preferredFont(forTextStyle: .largeTitle)
        title.adjustsFontForContentSizeCategory = true
        title.numberOfLines = 0
        let subtitle = UILabel()
        subtitle.text = "没有免费投屏档，也没有订阅。商店与服务端完成验证后才能开始连接。"
        subtitle.font = .preferredFont(forTextStyle: .body)
        subtitle.textColor = .secondaryLabel
        subtitle.numberOfLines = 0
        activationStatus.font = .preferredFont(forTextStyle: .footnote)
        activationStatus.textColor = .secondaryLabel
        activationStatus.numberOfLines = 0
        storeStatus.font = .preferredFont(forTextStyle: .footnote)
        storeStatus.textColor = .secondaryLabel
        storeStatus.numberOfLines = 0
        configureTextField(emailField, placeholder: "许可账户邮箱")
        emailField.keyboardType = .emailAddress
        emailField.textContentType = .emailAddress
        configureTextField(codeField, placeholder: "六位验证码")
        codeField.keyboardType = .numberPad
        codeField.textContentType = .oneTimeCode
        codeField.isSecureTextEntry = true
        emailField.addTarget(self, action: #selector(fieldsChanged), for: .editingChanged)
        codeField.addTarget(self, action: #selector(fieldsChanged), for: .editingChanged)

        configureButton(requestCodeButton, title: "发送验证码")
        configureButton(verifyCodeButton, title: "验证邮箱")
        configureButton(cancelActivationButton, title: "取消登录")
        configureButton(supporterButton, title: "购买支持档")
        configureButton(allDeviceButton, title: "购买全设备互联档")
        configureButton(restoreButton, title: "恢复购买")
        requestCodeButton.addTarget(self, action: #selector(requestCode), for: .touchUpInside)
        verifyCodeButton.addTarget(self, action: #selector(verifyCode), for: .touchUpInside)
        cancelActivationButton.addTarget(self, action: #selector(cancelActivation), for: .touchUpInside)
        supporterButton.addTarget(self, action: #selector(purchaseSupporter), for: .touchUpInside)
        allDeviceButton.addTarget(self, action: #selector(purchaseAllDevice), for: .touchUpInside)
        restoreButton.addTarget(self, action: #selector(restorePurchases), for: .touchUpInside)

        let stack = UIStackView(arrangedSubviews: [
            title,
            subtitle,
            activationStatus,
            emailField,
            requestCodeButton,
            codeField,
            verifyCodeButton,
            cancelActivationButton,
            card(title: "支持档 · ¥6", detail: "基础投屏、低延迟、本地墨迹与 Mac 主显示器"),
            card(title: "全设备互联档 · ¥66", detail: "继承支持档，只开放已有签名真机证据的设备方向"),
            card(title: "自提需求 · ¥666", detail: "一次可行性评估；独立服务条款，不是 App 功能开关"),
            supporterButton,
            allDeviceButton,
            restoreButton,
            storeStatus,
        ])
        stack.axis = .vertical
        stack.spacing = 14
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: safeAreaLayoutGuide.leadingAnchor, constant: 24),
            stack.trailingAnchor.constraint(equalTo: safeAreaLayoutGuide.trailingAnchor, constant: -24),
            stack.centerYAnchor.constraint(equalTo: safeAreaLayoutGuide.centerYAnchor),
        ])
        accessibilityIdentifier = "commercial-access-locked"
        emailField.accessibilityIdentifier = "activation-email"
        codeField.accessibilityIdentifier = "activation-code"
        requestCodeButton.accessibilityIdentifier = "activation-request-code"
        verifyCodeButton.accessibilityIdentifier = "activation-verify-code"
        access.onActivationStateChanged = { [weak self] _ in
            self?.renderActivation()
            self?.renderStore(self?.access?.purchaseCoordinator?.state)
        }
        access.onStoreStateChanged = { [weak self] state in self?.renderStore(state) }
        renderActivation()
        renderStore(access.purchaseCoordinator?.state)
    }

    required init?(coder: NSCoder) { nil }

    override func willMove(toWindow newWindow: UIWindow?) {
        if newWindow == nil {
            IPadCommercialLockedViewLifecycle.handleRemoval(
                castingAuthorized: access?.castingAuthorized ?? false,
                wipeCode: { [weak self] in self?.codeField.text = nil },
                cancelActivation: { [weak self] in self?.access?.cancelEmailActivation() }
            )
        }
        super.willMove(toWindow: newWindow)
    }

    private func card(title: String, detail: String) -> UIView {
        let titleLabel = UILabel()
        titleLabel.text = title
        titleLabel.font = .preferredFont(forTextStyle: .headline)
        let detailLabel = UILabel()
        detailLabel.text = detail
        detailLabel.font = .preferredFont(forTextStyle: .subheadline)
        detailLabel.textColor = .secondaryLabel
        detailLabel.numberOfLines = 0
        let content = UIStackView(arrangedSubviews: [titleLabel, detailLabel])
        content.axis = .vertical
        content.spacing = 5
        content.layoutMargins = UIEdgeInsets(top: 14, left: 14, bottom: 14, right: 14)
        content.isLayoutMarginsRelativeArrangement = true
        content.backgroundColor = .secondarySystemBackground
        content.layer.cornerRadius = 14
        return content
    }

    private func configureButton(_ button: UIButton, title: String) {
        var configuration = UIButton.Configuration.filled()
        configuration.title = title
        button.configuration = configuration
    }

    private func configureTextField(_ field: UITextField, placeholder: String) {
        field.placeholder = placeholder
        field.borderStyle = .roundedRect
        field.clearButtonMode = .whileEditing
        field.heightAnchor.constraint(equalToConstant: 44).isActive = true
    }

    @objc private func requestCode() {
        codeField.text = nil
        access?.requestEmailCode(emailField.text ?? "")
    }

    @objc private func verifyCode() {
        access?.verifyEmailCode(codeField.text ?? "")
        codeField.text = nil
    }

    @objc private func cancelActivation() {
        access?.cancelEmailActivation()
        codeField.text = nil
    }

    @objc private func fieldsChanged() {
        renderActivation()
    }

    @objc private func purchaseSupporter() {
        access?.purchaseSupporter()
    }

    @objc private func purchaseAllDevice() {
        access?.purchaseAllDevice()
    }

    @objc private func restorePurchases() {
        access?.restorePurchases()
    }

    private func renderActivation() {
        guard let access else { return }
        switch access.accountDeletionLocalStatus {
        case .serverDeleted:
            activationStatus.text = "服务器已删除账号；应用保持锁定。只有新的服务端签名授权成功存储后才会解除删除标记。"
            return
        case .serverDeletedLocalCleanupPartial:
            activationStatus.text = "服务器已删除账号，但部分本地清理未完成；应用保持锁定，旧授权不会恢复。"
            return
        case .none:
            break
        }
        switch access.activationState {
        case .locked:
            activationStatus.text = access.emailActivation == nil
                ? "许可账户服务未配置；应用保持锁定。"
                : "请输入购买账户邮箱；验证码不是许可证，也不会单独解锁投屏。"
        case .requestingEmailCode:
            activationStatus.text = "正在请求一次性邮箱验证码…"
        case .awaitingEmailCode:
            activationStatus.text = "验证码已发送；验证码短时有效且只能使用一次。"
        case .accountAuthenticated:
            activationStatus.text = "邮箱账户已认证；仍需 App Store 交易、设备证明和签名授权。"
        case .verifyingPaymentOrRestore:
            activationStatus.text = "正在验证 App Store 购买或恢复结果…"
        case .enrollingDevice:
            activationStatus.text = "正在提交本机设备证明…"
        case .refreshingGrant:
            activationStatus.text = "正在刷新设备绑定的签名授权…"
        case .authorized:
            activationStatus.text = "已获得签名授权；正在准备接收服务。"
        }
        let canRequest = access.emailActivation != nil
            && (access.activationState == .locked || access.activationState.isAwaiting)
        requestCodeButton.isEnabled = canRequest
        verifyCodeButton.isEnabled = access.activationState.isAwaiting
            && codeField.text?.utf8.count == 6
        cancelActivationButton.isEnabled = access.emailActivation != nil
    }

    private func renderStore(_ state: IPadStorePurchaseState?) {
        guard let access else { return }
        guard let state else {
            storeStatus.text = "需要先登录许可账户；本机交易不会直接解锁。"
            setStoreButtonsEnabled(false)
            return
        }
        switch state {
        case .unavailable:
            storeStatus.text = "商店适配不可用；应用保持锁定。"
            setStoreButtonsEnabled(false)
        case .loading:
            storeStatus.text = "正在读取 App Store 权益…"
            setStoreButtonsEnabled(false)
        case .ready(let products):
            let values = Dictionary(uniqueKeysWithValues: products.map { ($0.id, $0) })
            setButtonTitle(
                supporterButton,
                values[access.purchaseCoordinator?.supporterProductID ?? ""]
                    .map { "购买支持档 · \($0.displayPrice)" } ?? "购买支持档"
            )
            setButtonTitle(
                allDeviceButton,
                values[access.purchaseCoordinator?.allDeviceProductID ?? ""]
                    .map { "购买全设备互联档 · \($0.displayPrice)" } ?? "购买全设备互联档"
            )
            storeStatus.text = "App Store 价格已加载；购买后仍需服务端签名授权。"
            setStoreButtonsEnabled(access.activationState.isAccountAuthenticated)
        case .purchasing:
            storeStatus.text = "正在等待 App Store 完成购买…"
            setStoreButtonsEnabled(false)
        case .pending:
            storeStatus.text = "购买待处理；完成后会通过交易更新继续验证。"
            setStoreButtonsEnabled(false)
        case .cancelled:
            storeStatus.text = "购买已取消；应用仍保持锁定。"
            setStoreButtonsEnabled(access.activationState.isAccountAuthenticated)
        case .awaitingSignedGrant:
            storeStatus.text = "商店交易已由服务端接受；正在等待设备绑定的签名授权。"
            setStoreButtonsEnabled(false)
        case .failed:
            storeStatus.text = "购买或服务端验证失败；未创建投屏权限。"
            setStoreButtonsEnabled(access.activationState.isAccountAuthenticated)
        }
    }

    private func setStoreButtonsEnabled(_ enabled: Bool) {
        supporterButton.isEnabled = enabled
        allDeviceButton.isEnabled = enabled
        restoreButton.isEnabled = enabled
    }

    private func setButtonTitle(_ button: UIButton, _ title: String) {
        var configuration = button.configuration
        configuration?.title = title
        button.configuration = configuration
    }
}

private extension IPadCommercialActivationState {
    var isAwaiting: Bool {
        if case .awaitingEmailCode = self { return true }
        return false
    }
}

extension IPadRootViewController {
    func installCommercialLockedView() {
        guard commercialLockedView == nil else { return }
        display.isHidden = true
        status.isHidden = true
        wirelessStatus.isHidden = true
        fullscreenButton.isHidden = true
        wirelessButton.isHidden = true
        sourceButton.isHidden = true
        sourceButton.isEnabled = false
        let locked = IPadCommercialLockedView(access: commercialAccess)
        locked.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(locked)
        commercialLockedView = locked
        NSLayoutConstraint.activate([
            locked.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            locked.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            locked.topAnchor.constraint(equalTo: view.topAnchor),
            locked.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
    }

    func unlockAndStartReceiver() {
        guard isViewLoaded, coreAvailable else { return }
        commercialLockedView?.removeFromSuperview()
        commercialLockedView = nil
        display.isHidden = false
        status.isHidden = false
        wirelessStatus.isHidden = false
        fullscreenButton.isHidden = false
        wirelessButton.isHidden = false
        guard listener == nil else { return }
        startReceiver()
        renderGUI()
    }

    func lockAndStopReceiver() {
        guard isViewLoaded else { return }
        suspendReceiver()
        installCommercialLockedView()
    }

    func updateAccountSettingsAvailability(_ available: Bool) {
        navigationItem.rightBarButtonItem = available ? accountSettingsButton : nil
        guard !available,
              let navigation = presentedViewController as? UINavigationController,
              navigation.viewControllers.first is IPadAccountSettingsViewController else { return }
        dismiss(animated: true)
    }

    @objc func showAccountSettings() {
        guard commercialAccess.hasAuthenticatedAccount,
              presentedViewController == nil else { return }
        let settings = IPadAccountSettingsViewController(access: commercialAccess)
        let navigation = UINavigationController(rootViewController: settings)
        navigation.modalPresentationStyle = .formSheet
        present(navigation, animated: true)
    }
}
