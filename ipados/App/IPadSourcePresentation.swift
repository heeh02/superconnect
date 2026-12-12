import Network
import UIKit

extension IPadRootViewController {
    func configureSourceEntry() {
        sourceButton.translatesAutoresizingMaskIntoConstraints = false
        configureButton(sourceButton, title: "发送此 iPad 的画面")
        sourceButton.accessibilityIdentifier = "source-connect-and-capture"
        sourceButton.addTarget(self, action: #selector(showSourceSetup), for: .touchUpInside)
        sourceComposition = IPadSourceCompositionOwner(secureStore: secureStore)
        sourceComposition?.onState = { [weak self] value in
            Task { @MainActor [weak self] in self?.sourceState(value) }
        }
        sourceComposition?.onReceiversChanged = { [weak self] in
            self?.renderGUI()
        }
        sourceComposition?.onFinished = { [weak self] in
            guard let self, !self.isBackgrounded else { return }
            self.resumeReceiver()
            self.renderGUI()
        }
    }

    @objc func showSourceSetup() {
        guard coreAvailable, !isBackgrounded, let composition = sourceComposition else { return }
        if composition.isActive {
            composition.stop()
            status.text = "正在停止发送画面；随后恢复接收模式。"
            renderGUI()
            return
        }
        guard composition.entryState.enabled, presentedViewController == nil else { return }
        let receivers = composition.discoveredReceivers
        guard !receivers.isEmpty else {
            presentManualSourceSetup()
            return
        }
        let alert = UIAlertController(
            title: "发送此 iPad 的画面",
            message: "在 iPadOS 27 或更高版本上，请使用系统画面选择器确认分享。\n\n选择已发现的接收设备，或手动输入地址。",
            preferredStyle: .actionSheet
        )
        for receiver in receivers.prefix(8) {
            alert.addAction(UIAlertAction(title: receiver.name, style: .default) {
                [weak self] _ in self?.startSource(endpoint: receiver.endpoint)
            })
        }
        alert.addAction(UIAlertAction(title: "手动输入地址", style: .default) { [weak self] _ in
            self?.presentManualSourceSetup()
        })
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        if let popover = alert.popoverPresentationController {
            popover.sourceView = sourceButton
            popover.sourceRect = sourceButton.bounds
        }
        present(alert, animated: true)
    }

    func leaveBackground() {
        isBackgrounded = false
        resumeReceiver()
    }

    private func presentManualSourceSetup() {
        guard presentedViewController == nil else { return }
        let alert = UIAlertController(
            title: "手动连接接收设备",
            message: "在 iPadOS 27 或更高版本上，请使用系统画面选择器确认分享。",
            preferredStyle: .alert
        )
        alert.addTextField { field in
            field.placeholder = "接收设备主机或 IP"
            field.textContentType = .URL
            field.autocapitalizationType = .none
            field.autocorrectionType = .no
        }
        alert.addTextField { field in
            field.placeholder = "端口"
            field.keyboardType = .numberPad
        }
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: "连接并发送画面", style: .default) {
            [weak self, weak alert] _ in
            guard let self,
                  let hostText = alert?.textFields?.first?.text?.trimmingCharacters(
                    in: .whitespacesAndNewlines
                  ),
                  !hostText.isEmpty,
                  let portText = alert?.textFields?.last?.text,
                  let rawPort = UInt16(portText),
                  let port = NWEndpoint.Port(rawValue: rawPort) else {
                self?.status.text = "接收设备地址或端口无效。"
                return
            }
            self.startSource(endpoint: .hostPort(
                host: NWEndpoint.Host(hostText), port: port
            ))
        })
        present(alert, animated: true)
    }

    private func startSource(endpoint: NWEndpoint) {
        guard coreAvailable, !isBackgrounded, sourceComposition?.entryState.enabled == true else {
            status.text = "当前无法发起投屏，请确认系统版本和连接状态。"
            renderGUI()
            return
        }
        suspendReceiver()
        guard sourceComposition?.userDidRequestSource(endpoint: endpoint) == true else {
            status.text = "画面发送未启动，请检查接收设备地址和网络。"
            resumeReceiver()
            renderGUI()
            return
        }
        status.text = "正在连接接收设备；就绪并完成视频配置后才会启动画面发送。"
        renderGUI()
    }

    func sourceState(_ value: IPadSourceSessionState) {
        switch value {
        case .idle: break
        case .connecting: status.text = "正在连接接收设备…"
        case .authenticating(let peer): status.text = "正在认证接收设备 " + peer + "…"
        case .negotiating(let peer): status.text = "正在协商接收设备 " + peer + " 的能力…"
        case .ready(let peer):
            status.text = "此 iPad 已就绪；正在等待视频配置写入完成。"
            status.accessibilityValue = "画面发送已就绪：" + peer
        case .streaming(let peer): status.text = "正在向 " + peer + " 投屏。"
        case .closing: status.text = "正在停止发送画面…"
        case .closed: status.text = "画面发送已关闭。"
        case .failed(let reason): status.text = "画面发送已停止：" + reason
        }
        renderGUI()
    }
}
