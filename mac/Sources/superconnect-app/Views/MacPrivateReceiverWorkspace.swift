#if SC_MAC_PRIVATE_RECEIVER
import AppKit
import SwiftUI
import SuperconnectCore
import SuperconnectDesignSystem
import SuperconnectPrivateReverseSink

/// Resolves the caller-owned hosting window without creating another surface. The dashboard keeps
/// this identity so fullscreen commands and notifications cannot accidentally target a modal or a
/// different application window when focus changes.
struct MacReceiverHostingWindowReader: NSViewRepresentable {
    let resolve: (NSWindow) -> Void

    func makeNSView(context: Context) -> NSView { NSView(frame: .zero) }

    func updateNSView(_ nsView: NSView, context: Context) {
        guard let window = nsView.window else { return }
        DispatchQueue.main.async { resolve(window) }
    }
}

/// Receiver mode embedded in the app's one existing hosting window. Approval is an alert owned by
/// this view hierarchy; neither the service nor this adapter creates an NSWindow or another surface.
struct MacPrivateReceiverWorkspace: View {
    @ObservedObject var model: MacPrivateReceiverViewModel
    @Binding var isFullscreen: Bool
    @Binding var hostingWindow: NSWindow?
    @ObservedObject var mirrorPresenter: MacPrivateReceiverMirrorWindowPresenter

    init(
        model: MacPrivateReceiverViewModel,
        isFullscreen: Binding<Bool>,
        hostingWindow: Binding<NSWindow?>,
        mirrorPresenter: MacPrivateReceiverMirrorWindowPresenter
    ) {
        self.model = model
        self._isFullscreen = isFullscreen
        self._hostingWindow = hostingWindow
        self.mirrorPresenter = mirrorPresenter
    }

    var body: some View {
        Group {
            if isFullscreen {
                MacPrivateReceiverFullscreenView(
                    model: model,
                    isFullscreen: $isFullscreen,
                    hostingWindow: $hostingWindow
                )
            } else {
                dashboardPresentation
            }
        }
        .onReceive(NotificationCenter.default.publisher(
            for: NSWindow.didExitFullScreenNotification
        )) { notification in
            guard let window = notification.object as? NSWindow,
                  let hostingWindow,
                  window === hostingWindow else { return }
            if isFullscreen { isFullscreen = false }
        }
    }

    private var dashboardPresentation: some View {
        MacPrivateReceiverMirrorWorkspace(
            model: model,
            mirrorPresenter: mirrorPresenter
        )
    }

}
#endif

#if SC_MAC_PRIVATE_RECEIVER
struct MacPrivateReceiverCompactMirrorView: View {
    @ObservedObject var model: MacPrivateReceiverViewModel
    @Binding var isFullscreen: Bool
    @Binding var hostingWindow: NSWindow?
    let onStop: (() -> Void)?
    @State private var explicitOptIn = ReceiverDisplayModeContract.desktopInteractiveMirrorDefaultOptIn
    @State private var focused = false
    @State private var renderedGeometryRevision = 0
    @State var detailsVisible = false

    init(
        model: MacPrivateReceiverViewModel,
        isFullscreen: Binding<Bool>,
        hostingWindow: Binding<NSWindow?>,
        onStop: (() -> Void)? = nil
    ) {
        self.model = model
        self._isFullscreen = isFullscreen
        self._hostingWindow = hostingWindow
        self.onStop = onStop
    }

    var snapshot: MacPrivateReceiverPresentationSnapshot {
        model.presentation.snapshot
    }

    private var videoDimensionsValid: Bool {
        (16...8_192).contains(snapshot.videoWidth)
            && (16...8_192).contains(snapshot.videoHeight)
    }

    private var geometryValid: Bool {
        videoDimensionsValid
            && renderedGeometryRevision >= 0
            && model.videoView.presentedGeometryValid
            && model.videoView.renderedContentMatches(
                width: snapshot.videoWidth,
                height: snapshot.videoHeight
            )
    }

    private var active: Bool {
        snapshot.phase == .streaming || snapshot.phase == .degraded
    }

    /// The resolved remote-control intent is the peer consent/capability fact. Android's source
    /// effect owner remains responsible for withholding that intent when its Accessibility path is
    /// unavailable; this UI never invents a grant or opens a permission pane.
    private var negotiatedControl: Bool {
        active && model.negotiatedInputPolicy == .remoteControl
    }

    // This is the source-owned joint fact: the current authenticated peer profile selected the
    // exact RemoteControl axis, and the responder only publishes it after the Rust intent binding
    // is committed for this owner/session. It is not a Mac Accessibility probe or a local default;
    // unknown/legacy producers remain false.
    private var sourceRemoteControlFact: Bool {
        active && model.negotiatedInputPolicy == .remoteControl
    }
    private var sourceConsent: Bool { sourceRemoteControlFact }
    private var osInjectionAvailable: Bool { sourceRemoteControlFact }
    private var remoteControlRevoked: Bool {
        !active || model.negotiatedInputPolicy != .remoteControl
    }

    private var inputEnabled: Bool {
        !interactiveMirrorReleaseRequired && ReceiverDisplayModeContract.canCaptureDesktopInteractiveMirror(
            explicitOptIn: explicitOptIn,
            sessionReady: active,
            recordActive: active,
            controlNegotiated: negotiatedControl,
            sourceConsent: sourceConsent,
            osInjectionAvailable: osInjectionAvailable,
            presentedGeometryValid: geometryValid,
            focused: focused,
            contentHitTest: true
        ) && model.inputOwnershipState == .remote
    }

    private var interactiveMirrorReleaseRequired: Bool {
        ReceiverDisplayModeContract.requiresInteractiveMirrorRelease(
            explicitOptIn: explicitOptIn,
            sessionReady: active,
            recordActive: active,
            controlNegotiated: negotiatedControl,
            sourceConsent: sourceConsent,
            osInjectionAvailable: osInjectionAvailable,
            presentedGeometryValid: geometryValid,
            focused: focused,
            disconnected: !active,
            revoked: remoteControlRevoked
        )
    }

    private var aspectRatio: CGFloat {
        geometryValid
            ? CGFloat(snapshot.videoWidth) / CGFloat(snapshot.videoHeight)
            : 1.6
    }

    var body: some View {
        ZStack(alignment: .top) {
            Color.black.ignoresSafeArea()
            MacPrivateReceiverInteractiveVideoSurface(
                videoView: model.videoView,
                inputEnabled: inputEnabled,
                onInput: { model.sendInput($0) },
                onInputReset: { model.sendInputReset(reason: $0) },
                onGeometryChanged: { renderedGeometryRevision += 1 }
            )
            .aspectRatio(aspectRatio, contentMode: .fit)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.black)

            VStack(spacing: 0) {
                topChrome
                if detailsVisible { detailsPanel }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            focused = hostingWindow?.isKeyWindow == true
            resizeWindowToVideo()
        }
        .onReceive(NotificationCenter.default.publisher(
            for: NSWindow.didBecomeKeyNotification
        )) { notification in
            guard let window = notification.object as? NSWindow,
                  window === hostingWindow else { return }
            focused = true
            resizeWindowToVideo()
        }
        .onReceive(NotificationCenter.default.publisher(
            for: NSWindow.didResignKeyNotification
        )) { notification in
            guard let window = notification.object as? NSWindow,
                  window === hostingWindow else { return }
            focused = false
            explicitOptIn = false
            model.endInteractiveInput(reason: "focus_lost")
        }
        .onChange(of: snapshot.videoWidth) { _, _ in resizeWindowToVideo() }
        .onChange(of: snapshot.videoHeight) { _, _ in resizeWindowToVideo() }
        .onChange(of: hostingWindow?.windowNumber) { _, _ in
            focused = hostingWindow?.isKeyWindow == true
            resizeWindowToVideo()
        }
        .onDisappear {
            model.endInteractiveInput(reason: "mirror_disappear")
            explicitOptIn = false
        }
        .onChange(of: snapshot.phase) { _, phase in
            guard phase != .streaming, phase != .degraded else { return }
            explicitOptIn = false
            model.endInteractiveInput(reason: "session_not_active")
        }
        .onExitCommand(perform: exitFullscreen)
    }

    private var topChrome: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(model.presentation.connection.deviceName ?? "手机镜像")
                    .font(.headline)
                    .foregroundStyle(.white)
                Text(snapshot.phase == .streaming || snapshot.phase == .degraded
                     ? "\(MacReceiverExperienceCopy.text(.receiveScreen)) · \(Int(snapshot.videoWidth))×\(Int(snapshot.videoHeight))"
                     : "等待手机画面")
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.68))
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
            .layoutPriority(1)
            Spacer()
            Toggle(isOn: explicitOptInBinding) {
                Image(systemName: "cursorarrow.click")
                    .accessibilityLabel(MacReceiverExperienceCopy.controlToggleLabel(
                        inputPolicy: model.negotiatedInputPolicy,
                        ownership: model.inputOwnershipState
                    ))
            }
                .toggleStyle(.switch)
                .disabled(
                    !negotiatedControl || !sourceConsent || !osInjectionAvailable
                        || !geometryValid || !focused
                )
                .foregroundStyle(.white)
                .help(negotiatedControl
                      ? "\(MacReceiverExperienceCopy.text(.available))；仍需手机端同意与可用注入事实后发送输入"
                      : MacReceiverExperienceCopy.text(.peerNotReady))
            Button {
                isFullscreen ? exitFullscreen() : enterFullscreen()
            }
            label: {
                Image(systemName: isFullscreen ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
            }
            .buttonStyle(.bordered)
            .foregroundStyle(.white)
            .accessibilityLabel(MacReceiverExperienceCopy.text(isFullscreen ? .exitFullscreen : .fullscreen))
            Button { detailsVisible.toggle() } label: {
                Image(systemName: detailsVisible ? "info.circle.fill" : "info.circle")
            }
                .buttonStyle(.bordered)
                .foregroundStyle(.white)
                .accessibilityIdentifier("receiver-details-toggle")
            .accessibilityLabel(MacReceiverExperienceCopy.text(.restoreControls))
            Button {
                explicitOptIn = false
                detailsVisible = false
                if let onStop { onStop() } else { model.stopDisplayedPeer() }
            } label: {
                Image(systemName: "stop.fill")
            }
            .buttonStyle(.borderedProminent)
            .tint(.orange)
            .disabled(!model.isConnectionActive)
            .accessibilityIdentifier("receiver-peer-stop")
            .accessibilityLabel(MacReceiverExperienceCopy.text(.stop))
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(.black.opacity(0.62))
    }

    private var explicitOptInBinding: Binding<Bool> {
        Binding(
            get: { explicitOptIn },
            set: { value in
                if value {
                    explicitOptIn = model.beginInteractiveInput()
                } else {
                    model.endInteractiveInput(reason: "user_disabled")
                    explicitOptIn = false
                }
            }
        )
    }

    private func enterFullscreen() {
        guard !isFullscreen, let hostingWindow else { return }
        isFullscreen = true
        DispatchQueue.main.async {
            guard !hostingWindow.styleMask.contains(.fullScreen) else { return }
            hostingWindow.toggleFullScreen(nil)
        }
    }

    private func exitFullscreen() {
        guard isFullscreen else { return }
        isFullscreen = false
        guard let hostingWindow,
              hostingWindow.styleMask.contains(.fullScreen) else { return }
        DispatchQueue.main.async {
            guard hostingWindow.styleMask.contains(.fullScreen) else { return }
            hostingWindow.toggleFullScreen(nil)
        }
    }

    private func resizeWindowToVideo() {
        guard let hostingWindow,
              videoDimensionsValid,
              let screen = hostingWindow.screen ?? NSScreen.main else { return }
        let visible = screen.visibleFrame
        let size = MacPrivateReceiverMirrorWindowSizing.contentSize(
            videoWidth: Int(snapshot.videoWidth),
            videoHeight: Int(snapshot.videoHeight),
            visibleFrame: visible
        )
        hostingWindow.minSize = NSSize(width: 320, height: 240)
        hostingWindow.contentAspectRatio = NSSize(
            width: CGFloat(snapshot.videoWidth),
            height: CGFloat(snapshot.videoHeight)
        )
        DispatchQueue.main.async {
            guard hostingWindow.screen != nil else { return }
            hostingWindow.setContentSize(size)
        }
    }
}

private struct MacPrivateReceiverInteractiveVideoSurface: NSViewRepresentable {
    let videoView: ReceiverVideoView
    let inputEnabled: Bool
    let onInput: (InputEvent) -> Void
    let onInputReset: (String) -> Void
    let onGeometryChanged: () -> Void

    func makeNSView(context: Context) -> ReceiverVideoView { videoView }

    func updateNSView(_ nsView: ReceiverVideoView, context: Context) {
        nsView.onInputEvent = onInput
        nsView.onInputReset = onInputReset
        nsView.onGeometryChanged = onGeometryChanged
        nsView.setInteractiveInputEnabled(inputEnabled)
    }
}
#endif
