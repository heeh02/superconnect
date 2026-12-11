import UIKit

extension IPadRootViewController {
    func renderGUI() {
        guard isViewLoaded else { return }
        let authorized = commercialAccess.castingAuthorized
        guiState = IPadGUIProjection.receiver(
            authorized: authorized,
            hasSession: session != nil,
            hasDecodedFrame: hasDecodedFrame,
            fullscreen: isFullscreen,
            recovering: guiState == .recovering,
            terminal: guiState == .terminal
        )
        wirelessStatus.text = "无线接收：\(wirelessText(wirelessGUIState))"
        wirelessStatus.accessibilityValue = wirelessStatus.text
        status.accessibilityValue = guiState.rawValue
        wirelessButton.isEnabled = authorized
        fullscreenButton.isEnabled = authorized && hasDecodedFrame && !isFullscreen
        if let sourceComposition {
            sourceButton.isHidden = !sourceComposition.entryState.visible
            sourceButton.isEnabled = sourceComposition.entryState.enabled
                || sourceComposition.isActive
            configureButton(
                sourceButton,
                title: sourceComposition.isActive ? "停止发送画面" : "发送此 iPad 的画面"
            )
        } else {
            sourceButton.isHidden = true
            sourceButton.isEnabled = false
        }
    }

    private func wirelessText(_ value: IPadWirelessGUIState) -> String {
        switch value {
        case .disabled: "未启用"
        case .unavailable: "不可用"
        case .discovering: "发现中"
        case .pairing: "配对确认中"
        case .listening: "监听中"
        }
    }

    func configureButton(_ button: UIButton, title: String) {
        var configuration = UIButton.Configuration.tinted()
        configuration.title = title
        button.configuration = configuration
    }

    @objc func showWirelessSetup() {
        guard commercialAccess.castingAuthorized, presentedViewController == nil else { return }
        let alert = UIAlertController(
            title: "无线接收设置",
            message: "当前状态：\(wirelessText(wirelessGUIState))\n\n当前为无线接收模式；该模式不捕获本机屏幕且不注入远程输入。",
            preferredStyle: .actionSheet
        )
        alert.addAction(UIAlertAction(title: "完成", style: .cancel))
        if let popover = alert.popoverPresentationController {
            popover.sourceView = wirelessButton
            popover.sourceRect = wirelessButton.bounds
        }
        present(alert, animated: true)
    }

    func requestApproval(
        peer: String, name: String, completion: @escaping @Sendable (Bool) -> Void
    ) {
        guard presentedViewController == nil else { completion(false); return }
        wirelessGUIState = .pairing
        renderGUI()
        let alert = UIAlertController(
            title: "允许投屏连接？",
            message: "\(name) 请求连接到这台 iPad。仅在你认识此设备时允许。\n\n设备标识：\(peer)",
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "拒绝", style: .cancel) { [weak self] _ in
            completion(false)
            Task { @MainActor in
                self?.wirelessGUIState = .listening
                self?.renderGUI()
            }
        })
        alert.addAction(UIAlertAction(title: "允许", style: .default) { [weak self] _ in
            completion(true)
            Task { @MainActor in
                self?.wirelessGUIState = .listening
                self?.renderGUI()
            }
        })
        present(alert, animated: true)
    }

    func listenerState(_ value: IPadReceiverListenerState) {
        switch value {
        case .stopped:
            wirelessGUIState = .disabled
        case .waiting:
            wirelessGUIState = .discovering
            status.text = "正在等待本地网络可用…"
        case .ready:
            wirelessGUIState = .listening
            status.text = "通用 Rust 内核已验证；正在等待受信任设备。"
        case .failed:
            wirelessGUIState = .unavailable
            status.text = "本地网络接收服务启动失败。"
        }
        renderGUI()
    }
}
