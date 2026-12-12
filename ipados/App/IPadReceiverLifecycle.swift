import UIKit

extension IPadRootViewController {
    func suspendReceiver() {
        let oldGeneration = activeSessionGeneration
        activeSessionGeneration = 0
        let oldSession = session
        session = nil
        let oldListener = listener
        listener = nil
        wirelessGUIState = .disabled
        Task.detached(priority: .userInitiated) {
            oldSession?.close()
            oldListener?.stop()
        }
        resetVideoPipeline(generation: oldGeneration)
        if coreAvailable { status.text = "接收服务已暂停。" }
        renderGUI()
    }

    func resumeReceiver() {
        guard isViewLoaded, !isBackgrounded, coreAvailable,
              sourceComposition?.isActive != true, listener == nil else { return }
        startReceiver()
    }

    func startReceiver() {
        status.text = "正在启动安全接收服务…"
        do {
            let peerID = try secureStore.stablePeerID()
            let created = try IPadReceiverListener(
                peerID: peerID, serviceName: "Superconnect \(UIDevice.current.name)"
            ) { [weak self] transport in
                Task { @MainActor [weak self] in self?.accept(transport, peerID: peerID) }
            }
            created.onState = { [weak self, weak created] state in
                Task { @MainActor [weak self, weak created] in
                    guard let self, let created, self.listener === created else { return }
                    self.listenerState(state)
                }
            }
            listener = created
            created.start()
            wirelessGUIState = .discovering
            renderGUI()
        } catch {
            status.text = "无法访问安全设备身份；接收服务未启动。"
            wirelessGUIState = .unavailable
            renderGUI()
        }
    }
}
