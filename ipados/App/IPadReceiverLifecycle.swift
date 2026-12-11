import UIKit

extension IPadRootViewController {
    func suspendReceiver() {
        let oldGeneration = activeSessionGeneration
        activeSessionGeneration = 0
        let oldSession = session
        session = nil
        let oldListener = listener
        listener = nil
        Task.detached(priority: .userInitiated) {
            oldSession?.close()
            oldListener?.stop()
        }
        resetVideoPipeline(generation: oldGeneration)
        if coreAvailable { status.text = "接收服务已暂停。" }
        renderGUI()
    }

    func resumeReceiver() {
        guard isViewLoaded, !isBackgrounded, coreAvailable, commercialAccess.castingAuthorized,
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
            created.onState = { [weak self] state in
                Task { @MainActor [weak self] in self?.listenerState(state) }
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
