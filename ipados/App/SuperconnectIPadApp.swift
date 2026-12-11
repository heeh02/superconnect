import UIKit

@main
final class SuperconnectIPadAppDelegate: UIResponder, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        configurationForConnecting connectingSceneSession: UISceneSession,
        options: UIScene.ConnectionOptions
    ) -> UISceneConfiguration {
        let configuration = UISceneConfiguration(
            name: "Superconnect Standard",
            sessionRole: connectingSceneSession.role
        )
        configuration.delegateClass = SuperconnectIPadSceneDelegate.self
        return configuration
    }
}

@MainActor
final class SuperconnectIPadSceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?

    func scene(
        _ scene: UIScene,
        willConnectTo session: UISceneSession,
        options connectionOptions: UIScene.ConnectionOptions
    ) {
        guard let windowScene = scene as? UIWindowScene else { return }
        let created = UIWindow(windowScene: windowScene)
        created.rootViewController = UINavigationController(
            rootViewController: IPadRootViewController()
        )
        created.makeKeyAndVisible()
        window = created
    }

    func sceneDidEnterBackground(_ scene: UIScene) {
        root?.enterBackground()
    }

    func sceneWillEnterForeground(_ scene: UIScene) {
        root?.leaveBackground()
    }

    private var root: IPadRootViewController? {
        (window?.rootViewController as? UINavigationController)?.viewControllers.first
            as? IPadRootViewController
    }
}

@MainActor
final class IPadRootViewController: UIViewController {
    let commercialAccess = IPadCommercialAccessGate()
    let display = IPadReceiverDisplayView()
    let status = UILabel()
    let wirelessStatus = UILabel()
    let fullscreenButton = UIButton(type: .system)
    let wirelessButton = UIButton(type: .system)
    let sourceButton = UIButton(type: .system)
    let secureStore = IPadPairSecretStore()
    private let videoWorker = IPadVideoPipelineWorker(processor: IPadH264VideoProcessor())
    var listener: IPadReceiverListener?
    var session: IPadResponderSession?
    private var receiverProgress: IPadCanonicalReceiverProgress?
    private var latestProgress: IPadReceiverProgressSnapshot?
    private var lastProgressFeedbackAtUS: UInt64 = 0
    var activeSessionGeneration: UInt64 = 0
    var hasDecodedFrame = false
    var isFullscreen = false
    var guiState: IPadReceiverGUIState = .locked
    var wirelessGUIState: IPadWirelessGUIState = .disabled
    var previewConstraints: [NSLayoutConstraint] = []
    var coreAvailable = false
    var sourceComposition: IPadSourceCompositionOwner?
    var isBackgrounded = false
    weak var commercialLockedView: IPadCommercialLockedView?
    lazy var accountSettingsButton = UIBarButtonItem(
        title: "账户设置",
        style: .plain,
        target: self,
        action: #selector(showAccountSettings)
    )

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Superconnect"
        view.backgroundColor = .systemBackground
        display.translatesAutoresizingMaskIntoConstraints = false
        status.translatesAutoresizingMaskIntoConstraints = false
        status.textAlignment = .center
        status.numberOfLines = 0
        status.text = "正在验证通用内核…"
        wirelessStatus.font = .preferredFont(forTextStyle: .footnote)
        wirelessStatus.textColor = .secondaryLabel
        wirelessStatus.textAlignment = .center
        wirelessStatus.numberOfLines = 0
        wirelessStatus.text = "无线接收：未启用"
        configureButton(fullscreenButton, title: "进入全屏预览")
        configureButton(wirelessButton, title: "无线接收设置")
        configureSourceEntry()
        fullscreenButton.addTarget(self, action: #selector(enterFullscreen), for: .touchUpInside)
        wirelessButton.addTarget(self, action: #selector(showWirelessSetup), for: .touchUpInside)
        fullscreenButton.accessibilityIdentifier = "receiver-enter-fullscreen"
        wirelessButton.accessibilityIdentifier = "receiver-wireless-setup"
        view.addSubview(display)
        view.addSubview(status)
        view.addSubview(wirelessStatus)
        view.addSubview(fullscreenButton)
        view.addSubview(wirelessButton)
        view.addSubview(sourceButton)
        previewConstraints = [
            display.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 20),
            display.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -20),
            display.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 20),
            display.heightAnchor.constraint(equalTo: display.widthAnchor, multiplier: 10.0 / 16.0),
            status.topAnchor.constraint(equalTo: display.bottomAnchor, constant: 20),
            status.leadingAnchor.constraint(equalTo: display.leadingAnchor),
            status.trailingAnchor.constraint(equalTo: display.trailingAnchor),
            wirelessStatus.topAnchor.constraint(equalTo: status.bottomAnchor, constant: 10),
            wirelessStatus.leadingAnchor.constraint(equalTo: display.leadingAnchor),
            wirelessStatus.trailingAnchor.constraint(equalTo: display.trailingAnchor),
            fullscreenButton.topAnchor.constraint(equalTo: wirelessStatus.bottomAnchor, constant: 12),
            fullscreenButton.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            wirelessButton.topAnchor.constraint(equalTo: fullscreenButton.bottomAnchor, constant: 8),
            wirelessButton.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            sourceButton.topAnchor.constraint(equalTo: wirelessButton.bottomAnchor, constant: 8),
            sourceButton.centerXAnchor.constraint(equalTo: view.centerXAnchor),
        ]
        NSLayoutConstraint.activate(previewConstraints)
        fullscreenButton.isEnabled = false
        commercialAccess.onAccountSessionChanged = { [weak self] available in
            self?.updateAccountSettingsAvailability(available)
        }
        updateAccountSettingsAvailability(commercialAccess.hasAuthenticatedAccount)
        do {
            try IPadCoreABI.validate()
            coreAvailable = true
            commercialAccess.onGrantChanged = { [weak self] authorized in
                guard let self else { return }
                sourceComposition?.grantDidChange()
                if authorized { unlockAndStartReceiver() }
                else { lockAndStopReceiver() }
                renderGUI()
            }
            let restored = commercialAccess.restoreCachedGrant()
            guard restored else {
                installCommercialLockedView()
                return
            }
            startReceiver()
            renderGUI()
        } catch {
            status.text = "通用内核不可用；应用已停止连接。"
            guiState = .terminal
            renderGUI()
        }
    }

    func enterBackground() {
        isBackgrounded = true
        suspendReceiver()
    }

    func accept(_ transport: IPadLocalNetworkTransport, peerID: String) {
        guard session == nil else { transport.cancel(); return }
        guard let displayScreen = view.window?.windowScene?.screen else {
            transport.cancel(); return
        }
        let scale = displayScreen.scale
        let bounds = displayScreen.bounds
        let screen = IPadReceiverScreen(
            width: UInt32((bounds.width * scale).rounded()),
            height: UInt32((bounds.height * scale).rounded()),
            scale: scale,
            maximumRefreshRate: UInt32(displayScreen.maximumFramesPerSecond)
        )
        do {
            let created = try IPadResponderSession(
                transport: transport,
                secureStore: secureStore,
                localPeerID: peerID,
                deviceName: UIDevice.current.name,
                screen: screen,
                approval: { [weak self] peer, name, completion in
                    Task { @MainActor [weak self] in
                        self?.requestApproval(peer: peer, name: name, completion: completion)
                    }
                }
            )
            let progress = try IPadCanonicalReceiverProgress(
                generation: created.sessionGeneration,
                startedAtUS: IPadCanonicalReceiverProgress.nowUS()
            )
            let generation = created.sessionGeneration
            created.onState = { [weak self, weak created] state in
                Task { @MainActor [weak self, weak created] in
                    guard let self, let created else { return }
                    self.sessionState(state, owner: created, generation: generation)
                }
            }
            created.onVideoConfig = { [weak self, weak created] config in
                Task { @MainActor [weak self, weak created] in
                    guard let self, let created, self.isCurrentSession(created, generation: generation)
                    else { return }
                    self.status.text = "已认证；接收 \(config.width)×\(config.height) H.264。"
                    self.guiState = .preview
                    self.renderGUI()
                }
            }
            created.onVideo = { [weak self, weak created] accessUnit in
                Task { @MainActor [weak self, weak created] in
                    guard let self, let created,
                          self.isCurrentSession(created, generation: generation) else { return }
                    self.enqueue(
                        accessUnit, owner: created, generation: generation
                    )
                }
            }
            session = created
            activeSessionGeneration = generation
            receiverProgress = progress
            Task { @MainActor [weak self, weak created] in
                guard let self, let created,
                      self.isCurrentSession(created, generation: generation),
                      await self.videoWorker.start(generation: generation) else { return }
                created.start()
            }
            renderGUI()
        } catch {
            transport.cancel()
            status.text = "无法创建通用内核会话。"
            guiState = .recovering
            renderGUI()
        }
    }

    private func sessionState(
        _ value: IPadResponderState,
        owner: IPadResponderSession?,
        generation: UInt64
    ) {
        guard let owner, isCurrentSession(owner, generation: generation) else { return }
        switch value {
        case .connecting:
            guiState = .connecting
            status.text = "设备已连接；正在启动认证。"
        case .authenticating(let name):
            guiState = .connecting
            status.text = "正在认证 \(name)…"
        case .awaitingApproval(let name):
            wirelessGUIState = .pairing
            guiState = .connecting
            status.text = "等待确认 \(name) 的配对请求。"
        case .ready(let name):
            guiState = hasDecodedFrame ? .preview : .connecting
            status.text = "已安全连接 \(name)；等待视频。"
        case .streaming(let name):
            guiState = isFullscreen ? .presenting : .preview
            status.text = "正在接收 \(name) 的投屏。"
        case .closed:
            status.text = "连接已关闭；正在等待其他设备。"
            session = nil
            activeSessionGeneration = 0
            resetVideoPipeline(generation: generation)
            guiState = .activatedDisconnected
        case .failed:
            status.text = "连接认证或传输失败；正在等待其他设备。"
            session = nil
            activeSessionGeneration = 0
            resetVideoPipeline(generation: generation)
            guiState = .recovering
        }
        renderGUI()
    }

    private func enqueue(
        _ accessUnit: IPadVideoAccessUnit,
        owner: IPadResponderSession,
        generation: UInt64
    ) {
        guard isCurrentSession(owner, generation: generation),
              let progress = receiverProgress else { return }
        let input = IPadVideoPipelineInput(
            payload: accessUnit.payload,
            sourceFrameID: UInt64(accessUnit.sourceFrameID),
            keyframe: accessUnit.keyframe,
            metadataPresent: accessUnit.metadataPresent,
            streamEpoch: accessUnit.streamEpoch,
            receiverCompletedAtUS: accessUnit.receiverCompletedAtUS
        )
        Task { @MainActor [weak self, weak owner] in
            guard let self, let owner,
                  self.isCurrentSession(owner, generation: generation) else { return }
            let reservationResult = await self.videoWorker.reserve(
                input, generation: generation
            )
            let reservation: IPadVideoPipelineReservation
            switch reservationResult {
            case .reserved(let value): reservation = value
            case .rejected(.staleGeneration), .rejected(.inactive),
                 .rejected(.invalidGeneration), .rejected(.maximumInFlight):
                return
            case .rejected(.awaitingParameterSets), .rejected(.processor):
                return
            }
            let prepared = await self.videoWorker.prepare(reservation)
            guard prepared == .accepted,
                  self.isCurrentSession(owner, generation: generation) else {
                await self.videoWorker.cancel(reservation)
                return
            }
            let tracked: Bool
            do {
                tracked = try progress.receiverCompleted(accessUnit)
                if tracked {
                    try progress.decoderSubmitted(
                        frameID: UInt64(accessUnit.sourceFrameID),
                        atUS: IPadCanonicalReceiverProgress.nowUS()
                    )
                }
            } catch {
                await self.videoWorker.cancel(reservation)
                self.failVideoPipeline(
                    "通用内核拒绝了接收或解码提交事实。", owner: owner,
                    generation: generation, progress: progress, decoder: true
                )
                return
            }
            let admission = await self.videoWorker.commit(
                reservation, tracked: tracked
            ) { [weak self, weak owner] completion in
                Task { @MainActor [weak self, weak owner] in
                    guard let self, let owner else { return }
                    self.pipelineCompleted(
                        completion, owner: owner, generation: generation
                    )
                }
            }
            guard self.isCurrentSession(owner, generation: generation) else { return }
            switch admission {
            case .accepted:
                owner.receiverDecoderAccepted(
                    streamEpoch: accessUnit.streamEpoch,
                    sourceFrameID: UInt64(accessUnit.sourceFrameID),
                    keyframe: accessUnit.keyframe
                )
            case .rejected(.staleGeneration), .rejected(.inactive),
                 .rejected(.invalidGeneration):
                return
            case .rejected(.maximumInFlight), .rejected(.processor),
                 .rejected(.awaitingParameterSets):
                self.failVideoPipeline(
                    "视频工作队列已拒绝压缩帧。", owner: owner, generation: generation,
                    progress: progress, decoder: true
                )
            }
        }
    }

    private func pipelineCompleted(
        _ completion: IPadVideoPipelineCompletion,
        owner: IPadResponderSession,
        generation: UInt64
    ) {
        guard completion.generation == generation,
              isCurrentSession(owner, generation: generation),
              let progress = receiverProgress else { return }
        switch completion.result {
        case .failure(.awaitingParameterSets):
            return
        case .failure:
            failVideoPipeline(
                "视频解码器未能输出画面。", owner: owner, generation: generation,
                progress: progress, decoder: true
            )
        case .success(let frame):
            do {
                let frameID = frame.sourceFrameID
                if completion.tracked {
                    try progress.decoderOutput(frameID: frameID, atUS: frame.decodedAtUS)
                }
                owner.receiverDecoderOutput(
                    streamEpoch: completion.input.streamEpoch,
                    sourceFrameID: completion.input.sourceFrameID,
                    keyframe: completion.input.keyframe
                )
                guard display.enqueue(frame.sampleBuffer) else {
                    return failVideoPipeline(
                        "显示表面拒绝了已解码画面。", owner: owner, generation: generation,
                        progress: progress, decoder: false
                    )
                }
                hasDecodedFrame = true
                guiState = isFullscreen ? .presenting : .preview
                if completion.tracked {
                    let renderedAtUS = IPadCanonicalReceiverProgress.nowUS()
                    try progress.renderCalled(frameID: frameID, atUS: renderedAtUS)
                    try progress.observationEnded(
                        frameID: frameID,
                        atUS: max(renderedAtUS, IPadCanonicalReceiverProgress.nowUS()))
                    latestProgress = try progress.snapshot(
                        atUS: IPadCanonicalReceiverProgress.nowUS())
                    try sendProgressFeedbackIfDue()
                }
                renderGUI()
            } catch {
                failVideoPipeline(
                    "通用内核拒绝了接收进度事实。", owner: owner, generation: generation,
                    progress: progress, decoder: false
                )
            }
        }
    }

    private func failVideoPipeline(
        _ message: String,
        owner: IPadResponderSession,
        generation: UInt64,
        progress: IPadCanonicalReceiverProgress,
        decoder: Bool
    ) {
        guard isCurrentSession(owner, generation: generation), progress === receiverProgress else {
            return
        }
        if decoder {
            try? progress.fatalDecoder(atUS: IPadCanonicalReceiverProgress.nowUS())
        } else {
            try? progress.fatalRenderer(atUS: IPadCanonicalReceiverProgress.nowUS())
        }
        status.text = message
        session?.close()
        resetVideoPipeline(generation: generation)
        guiState = .recovering
        renderGUI()
    }

    func resetVideoPipeline(generation: UInt64 = 0) {
        let value = generation == 0 ? activeSessionGeneration : generation
        exitFullscreenForReceiverInterruption()
        receiverProgress = nil
        latestProgress = nil
        lastProgressFeedbackAtUS = 0
        hasDecodedFrame = false
        fullscreenButton.isEnabled = false
        Task { @MainActor [weak self] in
            guard let self else { return }
            await self.videoWorker.reset(generation: value)
            guard self.activeSessionGeneration == 0 || self.activeSessionGeneration == value else {
                return
            }
            self.display.flush()
            if self.session == nil && self.commercialAccess.castingAuthorized {
                self.guiState = .activatedDisconnected
            }
            self.renderGUI()
        }
    }

    private func sendProgressFeedbackIfDue() throws {
        guard let latestProgress, let session else { return }
        let now = IPadCanonicalReceiverProgress.nowUS()
        guard lastProgressFeedbackAtUS == 0 || now - lastProgressFeedbackAtUS >= 250_000 else {
            return
        }
        try session.sendReceiverProgress(latestProgress)
        lastProgressFeedbackAtUS = now
    }

    private func isCurrentSession(
        _ owner: IPadResponderSession,
        generation: UInt64
    ) -> Bool {
        session === owner && activeSessionGeneration == generation
            && owner.sessionGeneration == generation
    }

}
