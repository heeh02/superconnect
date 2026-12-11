#if SC_MAC_PRIVATE_RECEIVER
import AppKit
import Combine
import SwiftUI
import SuperconnectCore
import SuperconnectDesignSystem
import SuperconnectPrivateReverseSink

enum MacPrivateReceiverMirrorWindowSizing {
    static let defaultPortraitWidth: CGFloat = 360
    static let defaultLandscapeWidth: CGFloat = 900
    static let maxWidthFraction: CGFloat = 0.78
    static let maxHeightFraction: CGFloat = 0.84

    static func contentSize(
        videoWidth: Int,
        videoHeight: Int,
        visibleFrame: NSRect?
    ) -> NSSize {
        let width = CGFloat(videoWidth)
        let height = CGFloat(videoHeight)
        guard width >= 16, height >= 16, width.isFinite, height.isFinite else {
            return NSSize(width: defaultPortraitWidth, height: 640)
        }

        let aspect = width / height
        let defaultWidth = aspect < 1 ? defaultPortraitWidth : defaultLandscapeWidth
        guard let visibleFrame else {
            return NSSize(width: defaultWidth, height: defaultWidth / aspect)
        }

        let maxWidth = min(1_000, visibleFrame.width * maxWidthFraction)
        let maxHeight = min(900, visibleFrame.height * maxHeightFraction)
        var targetWidth = min(defaultWidth, maxWidth)
        var targetHeight = targetWidth / aspect
        if targetHeight > maxHeight {
            targetHeight = maxHeight
            targetWidth = targetHeight * aspect
        }
        return NSSize(width: targetWidth, height: targetHeight)
    }
}

/// Owns the optional top-level phone mirror window. The receiver service and view model remain the
/// only session owners; this class only coordinates AppKit window lifetime and the existing Stop/BYE
/// command path.
@MainActor
final class MacPrivateReceiverMirrorWindowPresenter: NSObject, ObservableObject, NSWindowDelegate {
    let model: MacPrivateReceiverViewModel
    private var window: NSWindow?
    private var closing = false
    private struct SuppressedSessionFence: Equatable {
        let serviceLifetimeID: UInt64
        let sessionGeneration: UInt64
    }

    /// Keep a stopped Session generation blocked until a different authenticated generation or
    /// rebuilt service lifetime arrives.
    /// A late streaming publisher value from the old owner must not recreate the mirror while its
    /// canonical Bye/release is still in flight.
    private var suppressedSession: SuppressedSessionFence?
    private var cancellables = Set<AnyCancellable>()

    init(model: MacPrivateReceiverViewModel) {
        self.model = model
        super.init()
        model.$presentation
            .sink { [weak self] presentation in
                self?.apply(presentation, activateIfNeeded: false)
            }
            .store(in: &cancellables)
        model.$inputOwnershipState
            .sink { [weak self] ownership in
                self?.updateWindowTitle(ownership: ownership)
            }
            .store(in: &cancellables)
    }

    var isOpen: Bool { window != nil }

    var canOpen: Bool {
        canOpen(model.presentation)
    }

    private func canOpen(_ presentation: MacPrivateReceiverDashboardPresentation) -> Bool {
        guard !isSuppressed(presentation) else { return false }
        return switch presentation.snapshot.phase {
        case .streaming, .degraded:
            true
        default:
            false
        }
    }

    func updateForPresentation() {
        apply(model.presentation, activateIfNeeded: false)
    }

    private func apply(
        _ presentation: MacPrivateReceiverDashboardPresentation,
        activateIfNeeded: Bool
    ) {
        if canOpen(presentation) {
            if let window {
                updateWindowTitle(presentation: presentation, ownership: model.inputOwnershipState)
                if activateIfNeeded {
                    window.makeKeyAndOrderFront(nil)
                    NSApp.activate(ignoringOtherApps: true)
                }
            } else {
                createWindow(for: presentation, activate: activateIfNeeded)
            }
        } else if isOpen && !Self.keepWindowDuringTransition(presentation.snapshot.phase) {
            closeWithoutStopping()
        }
    }

    private func isSuppressed(
        _ presentation: MacPrivateReceiverDashboardPresentation
    ) -> Bool {
        guard let suppressedSession else { return false }
        guard model.serviceLifetimeID == suppressedSession.serviceLifetimeID else {
            self.suppressedSession = nil
            return false
        }
        // A streaming value without an exact identity cannot prove that this is a new owner.
        guard let current = presentation.connection.sessionGeneration else { return true }
        if current == suppressedSession.sessionGeneration { return true }
        self.suppressedSession = nil
        return false
    }

    private static func keepWindowDuringTransition(
        _ phase: MacPrivateReceiverPresentationPhase
    ) -> Bool {
        switch phase {
        case .authenticating, .awaitingApproval, .preparingMedia, .awaitingAnchor, .recovering:
            true
        default:
            false
        }
    }

    func show() {
        guard canOpen else { return }
        if let window {
            updateWindowTitle(ownership: model.inputOwnershipState)
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        createWindow(for: model.presentation, activate: true)
    }

    private func createWindow(
        for presentation: MacPrivateReceiverDashboardPresentation,
        activate: Bool
    ) {
        let root = MacPrivateReceiverMirrorWindowRoot(model: model) { [weak self] in
            self?.stopAndClose()
        }
        let hosting = NSHostingController(rootView: root)
        let window = NSWindow(contentViewController: hosting)
        window.title = windowTitle(presentation: presentation, ownership: model.inputOwnershipState)
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        window.minSize = NSSize(width: 320, height: 240)
        let contentSize = initialSize(for: presentation)
        window.setContentSize(contentSize)
        if presentation.snapshot.videoWidth >= 16,
           presentation.snapshot.videoHeight >= 16 {
            window.contentAspectRatio = NSSize(
                width: CGFloat(presentation.snapshot.videoWidth),
                height: CGFloat(presentation.snapshot.videoHeight)
            )
        }
        window.isReleasedWhenClosed = false
        window.delegate = self
        self.window = window
        window.center()
        if activate {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        } else {
            window.orderFront(nil)
        }
    }

    private func updateWindowTitle(ownership: PortableInputOwnershipState) {
        updateWindowTitle(presentation: model.presentation, ownership: ownership)
    }

    private func updateWindowTitle(
        presentation: MacPrivateReceiverDashboardPresentation,
        ownership: PortableInputOwnershipState
    ) {
        window?.title = windowTitle(presentation: presentation, ownership: ownership)
    }

    private func windowTitle(
        presentation: MacPrivateReceiverDashboardPresentation,
        ownership: PortableInputOwnershipState
    ) -> String {
        let mode = ownership == .remote
            ? MacReceiverExperienceCopy.text(.active)
            : MacReceiverExperienceCopy.text(.viewOnly)
        return "\(presentation.connection.deviceName ?? "手机镜像") · \(mode)"
    }

    func stopAndClose() {
        guard !closing else { return }
        suppressedSession = model.presentation.connection.sessionGeneration.map {
            .init(serviceLifetimeID: model.serviceLifetimeID, sessionGeneration: $0)
        }
        closing = true
        model.stopDisplayedPeer()
        let closingWindow = window
        window = nil
        closingWindow?.close()
        closing = false
    }

    func closeWithoutStopping() {
        guard !closing else { return }
        closing = true
        let closingWindow = window
        window = nil
        closingWindow?.close()
        closing = false
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard window === sender else { return true }
        if !closing {
            suppressedSession = model.presentation.connection.sessionGeneration.map {
                .init(serviceLifetimeID: model.serviceLifetimeID, sessionGeneration: $0)
            }
            closing = true
            model.stopDisplayedPeer()
            window = nil
            closing = false
        }
        return true
    }

    func windowWillClose(_ notification: Notification) {
        guard let sender = notification.object as? NSWindow, window === sender else { return }
        if !closing {
            suppressedSession = model.presentation.connection.sessionGeneration.map {
                .init(serviceLifetimeID: model.serviceLifetimeID, sessionGeneration: $0)
            }
            closing = true
            model.stopDisplayedPeer()
        }
        window = nil
        closing = false
    }

    private func initialSize(
        for presentation: MacPrivateReceiverDashboardPresentation
    ) -> NSSize {
        MacPrivateReceiverMirrorWindowSizing.contentSize(
            videoWidth: Int(presentation.snapshot.videoWidth),
            videoHeight: Int(presentation.snapshot.videoHeight),
            visibleFrame: NSScreen.main?.visibleFrame
        )
    }
}

private struct MacPrivateReceiverMirrorWindowRoot: View {
    @ObservedObject var model: MacPrivateReceiverViewModel
    let onStop: () -> Void
    @State private var isFullscreen = false
    @State private var hostingWindow: NSWindow?

    var body: some View {
        MacPrivateReceiverCompactMirrorView(
            model: model,
            isFullscreen: $isFullscreen,
            hostingWindow: $hostingWindow,
            onStop: onStop
        )
        .background(MacReceiverHostingWindowReader { window in
            if hostingWindow !== window { hostingWindow = window }
        })
    }
}

struct MacPrivateReceiverMirrorWorkspace: View {
    @ObservedObject var model: MacPrivateReceiverViewModel
    @ObservedObject var mirrorPresenter: MacPrivateReceiverMirrorWindowPresenter
    @State private var pendingCredentialRecoveryID: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Label(MacReceiverExperienceCopy.text(.receiveScreen), systemImage: "arrow.down.left.square")
                .font(.title2.weight(.semibold))
            Text(model.presentation.connection.deviceName.map { "来自 \($0)" } ?? "等待其他设备连接")
                .font(.headline)
            Text(statusText)
                .foregroundStyle(.secondary)
            if let recovery = model.credentialRecovery {
                credentialRecoveryCard(recovery)
            }
            HStack(spacing: 10) {
                Button("打开\(MacReceiverExperienceCopy.text(.receiveScreen))") { mirrorPresenter.show() }
                    .buttonStyle(.borderedProminent)
                    .disabled(!mirrorPresenter.canOpen)
                    .accessibilityIdentifier("receiver-open-mirror")
                Button(MacReceiverExperienceCopy.text(.stop)) { mirrorPresenter.stopAndClose() }
                    .buttonStyle(.bordered)
                    .disabled(!model.isConnectionActive)
                    .accessibilityIdentifier("receiver-stop-current")
            }
            Text("接收画面不需要本机屏幕录制或辅助功能权限。镜像窗口可独立缩放；关闭窗口会停止当前接收，但主窗口仍可继续选择设备。")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer()
        }
        .padding(28)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(SuperconnectTheme.canvas)
        .onAppear { mirrorPresenter.updateForPresentation() }
        .onChange(of: model.presentation.snapshot.phase) { _, _ in
            mirrorPresenter.updateForPresentation()
        }
        .onChange(of: model.credentialRecovery?.id) { _, current in
            guard let pendingCredentialRecoveryID,
                  pendingCredentialRecoveryID != current else { return }
            self.pendingCredentialRecoveryID = nil
        }
        .confirmationDialog(
            "忘记\(pendingCredentialRecovery?.deviceLabel ?? "此设备")？",
            isPresented: credentialRecoveryConfirmationPresented,
            titleVisibility: .visible
        ) {
            Button("忘记并重新配对", role: .destructive) {
                guard let pendingCredentialRecoveryID else { return }
                self.pendingCredentialRecoveryID = nil
                model.forgetCredential(presentationID: pendingCredentialRecoveryID)
            }
            Button("取消", role: .cancel) {
                pendingCredentialRecoveryID = nil
            }
        } message: {
            Text("只会移除这台设备的缓存配对凭据。下次连接仍需在本机明确允许，不会影响其他已配对设备。")
        }
    }

    private func credentialRecoveryCard(
        _ recovery: MacPrivateReceiverCredentialRecoveryPresentation
    ) -> some View {
        GroupBox("重新配对") {
            VStack(alignment: .leading, spacing: 8) {
                Text("\(recovery.deviceLabel) 的缓存配对未能完成认证。")
                Text("配对指纹：\(recovery.peerFingerprint)")
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                if recovery.removalFailed {
                    Text("未能移除这台设备的配对信息；原凭据仍保留。")
                        .font(.caption)
                        .foregroundStyle(.red)
                }
                Button("忘记此设备并重新配对", role: .destructive) {
                    pendingCredentialRecoveryID = recovery.id
                }
                .accessibilityIdentifier("receiver-forget-cached-peer")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(8)
        }
    }

    private var credentialRecoveryConfirmationPresented: Binding<Bool> {
        Binding(
            get: { pendingCredentialRecoveryID != nil },
            set: { visible in
                if !visible { pendingCredentialRecoveryID = nil }
            }
        )
    }

    private var pendingCredentialRecovery: MacPrivateReceiverCredentialRecoveryPresentation? {
        guard let current = model.credentialRecovery,
              current.id == pendingCredentialRecoveryID else { return nil }
        return current
    }

    private var statusText: String {
        switch model.presentation.snapshot.phase {
        case .idle: "接收服务已启动，等待对端。"
        case .listening: "正在等待可信设备发起连接。"
        case .authenticating: "正在确认设备身份。"
        case .awaitingApproval: "请确认可信设备的连接请求。"
        case .preparingMedia, .awaitingAnchor: "正在准备画面。"
        case .streaming:
            "\(MacReceiverExperienceCopy.streamingMode(inputPolicy: model.negotiatedInputPolicy, ownership: model.inputOwnershipState)) · \(model.presentation.snapshot.videoWidth)×\(model.presentation.snapshot.videoHeight)"
        case .recovering: "连接暂断，正在恢复。"
        case .degraded:
            "\(MacReceiverExperienceCopy.degradedMode(inputPolicy: model.negotiatedInputPolicy, ownership: model.inputOwnershipState)) · 连接质量受限。"
        case .failed: "本次接收未完成，请重新连接。"
        }
    }

}
#endif
