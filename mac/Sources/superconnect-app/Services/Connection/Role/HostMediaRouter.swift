import Foundation
import SuperconnectCore
import SuperconnectProducer

struct HostMediaSessionContext {
    let generation: Int
    let host: String
    let avoidVirtualInterfaces: Bool
    let lowLatencyEnabled: Bool
    let bitrateMbps: Int
    let session: Session
    let transport: TcpTransport
    let opticalEvidenceSessionLease: MacOpticalEvidenceSessionLease?
}

/// Owns the producer generation, optional-video activation, frame routing and send-gate accounting.
/// Every encoder callback validates the producer identity under the shared frame lock before acting.
final class HostMediaRouter: @unchecked Sendable {
    struct Hooks {
        let isCurrentGeneration: (Int) -> Bool
        let retry: (Int) -> Void
        let connected: () -> Void
        let diag: (String) -> Void
        let opticalEvidenceTerminal: (String) -> Void
    }

    let lifeQ: DispatchQueue
    private let frameLock: NSLock
    private let sourceConfiguration: MacSourceConfigurationResolver
    private let telemetry: HostTelemetryRuntime
    let reliableGate: HostReliableVideoGate
    let mediaLedger = HostMediaLedgerDriver()
    let mediaRecovery = HostMediaRecoveryController()
    var recoveryTimers: [UInt64: DispatchWorkItem] = [:]
    var pendingRecoveryAnchor: PendingRecoveryAnchor?
    var hooks: Hooks?
    var producer: Producer?
    var optionalVideoSender: OptionalVideoSender?
    var activation = OptionalVideoActivation.inactive {
        didSet { telemetry.setOptionalRoute(activation.observation) }
    }
    private var udpActive = false
    private var recoveryPending = false
    var currentContext: HostMediaSessionContext?
    private var currentSource: DisplayCaptureSource?
    var streamEpoch = UInt64.random(in: 1...UInt64.max)
    private var frames = 0
    private var bytes = 0
    private var lastForcedKeyframeNs: UInt64 = 0

    private var bitrateMbps = 50
    private var adaptiveMbps = 0
    private var keyframeReqWindow = 0
    private var adaptiveCleanTicks = 0
    private var bppFloorMbps = 12
    private var negotiatedFPS = 60

    init(
        lifeQ: DispatchQueue,
        frameLock: NSLock,
        sourceConfiguration: MacSourceConfigurationResolver,
        telemetry: HostTelemetryRuntime
    ) {
        self.lifeQ = lifeQ
        self.frameLock = frameLock
        self.sourceConfiguration = sourceConfiguration
        self.telemetry = telemetry
        self.reliableGate = HostReliableVideoGate(lock: frameLock)
        configureMediaRecovery()
    }

    func configure(hooks: Hooks) { self.hooks = hooks }

    func beginSession() {
        if !mediaLedger.advance(.sessionReset) {
            hooks?.diag("media ledger session reset failed closed")
        }
        activation = .inactive
        frameLock.lock()
        udpActive = false
        recoveryPending = false
        frameLock.unlock()
        endMediaRecovery()
    }

    func setBitrate(_ mbps: Int) {
        bitrateMbps = mbps
        if optionalVideoSender != nil {
            adaptiveMbps = adaptiveMbps == 0 ? mbps : min(adaptiveMbps, mbps)
            producer?.setBitrate(adaptiveMbps * 1_000_000)
            optionalVideoSender?.setRate(targetBps: adaptiveMbps * 1_000_000, fps: negotiatedFPS)
        } else {
            producer?.setBitrate(mbps * 1_000_000)
        }
    }

    var hasOptionalVideo: Bool { optionalVideoSender != nil }

    func endSession() -> Producer? {
        frameLock.lock()
        let old = producer
        producer = nil
        udpActive = false
        recoveryPending = false
        frameLock.unlock()
        if !mediaLedger.advance(.disconnected) {
            hooks?.diag("media ledger disconnect drain failed closed")
        }
        optionalVideoSender?.stop()
        optionalVideoSender = nil
        activation = .inactive
        adaptiveMbps = 0
        keyframeReqWindow = 0
        currentContext = nil
        currentSource = nil
        reliableGate.invalidate()
        endMediaRecovery()
        return old
    }

    func detachProducer() -> Producer? {
        frameLock.lock()
        let old = producer
        producer = nil
        frameLock.unlock()
        if !mediaLedger.advance(.reconfigured) {
            hooks?.diag("media ledger reconfigure drain failed closed")
        }
        reliableGate.invalidate()
        currentSource = nil
        return old
    }

    func prepareOptionalVideo(context: HostMediaSessionContext) -> Bool {
        currentContext = context
        bitrateMbps = context.bitrateMbps
        if activation == .downgraded { return false }
        if optionalVideoSender != nil { return true }
        let session = context.session
        guard context.lowLatencyEnabled, context.avoidVirtualInterfaces,
              session.hasAuthenticatedRecords,
              session.peerUdpVideoVersion == Int(OptionalVideoDriver.wireVersion),
              session.peerMediaRecoveryVersion == 1,
              hostMediaRecoveryRuntimeAvailable(),
              session.peerUdpVideoPort > 0,
              let port = UInt16(exactly: session.peerUdpVideoPort) else {
            if context.lowLatencyEnabled {
                hooks?.diag("low-latency preference inactive: VIDEO remains TCP (wireless=\(context.avoidVirtualInterfaces) udpPort=\(session.peerUdpVideoPort) udpVersion=\(session.peerUdpVideoVersion) recoveryVersion=\(session.peerMediaRecoveryVersion))")
            }
            return false
        }
        guard let sender = OptionalVideoDriver.makeSender(
            host: context.host,
            port: port,
            avoidVirtualInterfaces: context.avoidVirtualInterfaces,
            onFailure: { [weak self] message in
                self?.lifeQ.async {
                    guard let self else { return }
                    self.hooks?.diag("optional video socket failed: \(message)")
                    self.downgradeToReliable(reason: "optional video socket failed")
                }
            }
        ) else { return false }
        optionalVideoSender = sender
        startProbing()
        hooks?.diag("low-latency probing: UDP socket → \(context.host):\(port), P-frames on TCP until probe ack")
        return true
    }

    private func startProbing() {
        let token = UInt32.random(in: 1...UInt32.max)
        activation = .probing(token: token, attemptsLeft: 2)
        optionalVideoSender?.sendProbe(token: token)
        for delayMs in [150, 300] {
            lifeQ.asyncAfter(deadline: .now() + .milliseconds(delayMs)) { [weak self] in
                guard let self, case .probing(let current, let left) = self.activation,
                      current == token, left > 0 else { return }
                self.activation = .probing(token: token, attemptsLeft: left - 1)
                self.optionalVideoSender?.sendProbe(token: token)
            }
        }
        lifeQ.asyncAfter(deadline: .now() + .milliseconds(600)) { [weak self] in
            guard let self, case .probing(let current, _) = self.activation,
                  current == token else { return }
            self.downgradeToReliable(reason: "probe timeout — UDP path to tablet unreachable")
        }
    }

    func handleProbeAck(_ token: UInt32) {
        guard case .probing(let current, _) = activation, current == token else { return }
        activation = .arming
        frameLock.lock(); udpActive = false; recoveryPending = true; frameLock.unlock()
        hooks?.diag("UDP probe ack — reliable anchor transaction arming")
        if let resolution = producer?.encodedResolution, let context = currentContext {
            let caps = context.session.peerCaps
            context.session.sendVideoConfig(
                width: resolution.width, height: resolution.height,
                codec: sourceConfiguration.codec(from: caps).rawValue,
                hdr: sourceConfiguration.hdrEnabled(from: caps) ? "pq" : "off",
                lowLatency: true, refreshRate: negotiatedFPS)
        }
        startMediaRecovery(reason: "probe_ack")
    }

    func handleAnchorAccepted(epoch: UInt64, sourceFrameID: UInt32) {
        hooks?.diag("legacy anchor acceptance ignored for optional routing epoch=\(epoch) source=\(sourceFrameID)")
    }

    func requestKeyframe(reason: String?) {
        let now = DispatchTime.now().uptimeNanoseconds
        frameLock.lock()
        let due = now &- lastForcedKeyframeNs >= 400_000_000
        if due { lastForcedKeyframeNs = now }
        let currentProducer = due ? producer : nil
        frameLock.unlock()
        if optionalVideoSender != nil {
            startMediaRecovery(reason: reason ?? "peer_loss")
        } else {
            currentProducer?.forceKeyframe()
        }
        lifeQ.async { [weak self] in
            guard let self, self.optionalVideoSender != nil, self.adaptiveMbps > 0 else { return }
            switch reason {
            case nil, "udp_gap", "udp_reassembly_overflow": break
            default:
                self.hooks?.diag("keyframe requested (reason=\(reason ?? "?")) — non-congestion, bitrate unchanged")
                return
            }
            self.keyframeReqWindow += 1
            if self.keyframeReqWindow >= 3 {
                self.keyframeReqWindow = 0
                let previous = self.adaptiveMbps
                self.adaptiveCongestionCut()
                self.applyAdaptiveTarget(previous: previous, reason: "immediate, loss burst")
            }
        }
    }

    func downgradeToReliable(reason: String) {
        if rejectOpticalDowngradeIfNeeded() { return }
        guard activation != .downgraded else { return }
        let wasLive = optionalVideoSender != nil
        activation = .downgraded
        frameLock.lock(); udpActive = false; recoveryPending = false; frameLock.unlock()
        endMediaRecovery()
        optionalVideoSender?.stop()
        optionalVideoSender = nil
        guard wasLive else { return }
        hooks?.diag("UDP video DOWNGRADED to TCP for this session (\(reason))")
        if let resolution = producer?.encodedResolution, let context = currentContext {
            let caps = context.session.peerCaps
            context.session.sendVideoConfig(
                width: resolution.width, height: resolution.height,
                codec: sourceConfiguration.codec(from: caps).rawValue,
                hdr: sourceConfiguration.hdrEnabled(from: caps) ? "pq" : "off",
                lowLatency: false, refreshRate: negotiatedFPS)
        }
        adaptiveMbps = 0
        keyframeReqWindow = 0
        guard let source = currentSource, let context = currentContext else {
            producer?.forceKeyframe()
            return
        }
        let identity = ObjectIdentifier(source)
        let caps = context.session.peerCaps
        frameLock.lock(); let old = producer; producer = nil; frameLock.unlock()
        if !mediaLedger.advance(.reconfigured) {
            hooks?.diag("media ledger UDP downgrade drain failed closed")
        }
        Task { [weak self] in
            if let old { await old.stop() }
            self?.lifeQ.async {
                guard let self, let liveSource = self.currentSource,
                      ObjectIdentifier(liveSource) == identity,
                      self.hooks?.isCurrentGeneration(context.generation) == true,
                      self.activation == .downgraded else { return }
                self.hooks?.diag("UDP downgrade: rebuilding producer with TCP encoder profile")
                self.buildProducer(source: liveSource, caps: caps, context: context, useOptionalVideo: false)
            }
        }
    }

    func buildProducer(
        source: DisplayCaptureSource,
        caps: [String: Any]?,
        context: HostMediaSessionContext,
        useOptionalVideo: Bool
    ) {
        guard hooks?.isCurrentGeneration(context.generation) == true else { return }
        let opticalClaim = claimOpticalConfiguration(for: context)
        guard opticalClaim.accepted else { return }
        currentContext = context
        currentSource = source
        bitrateMbps = context.bitrateMbps
        let codec = sourceConfiguration.codec(from: caps)
        let hdr = sourceConfiguration.hdrEnabled(from: caps)
        streamEpoch &+= 1
        if streamEpoch == 0 { streamEpoch = 1 }
        let epoch = streamEpoch
        let metaVersion = context.session.peerFrameMetaVersion >= Int(VideoFrameMeta.latestVersion)
            ? VideoFrameMeta.latestVersion : VideoFrameMeta.version
        let writer = ReliableVideoFrameWriter(session: context.session, transport: context.transport)
        let timing = sourceConfiguration.timingProfile(from: caps, lowLatency: useOptionalVideo, codec: codec)
        negotiatedFPS = timing.encodeFps
        let bounds = source.bounds()
        telemetry.setStream(
            resolution: "\(Int(bounds.width))×\(Int(bounds.height))",
            codec: codec.rawValue.uppercased() + (hdr ? " · HDR10" : ""))
        let prod = Producer(
            captureSource: source, fps: negotiatedFPS, captureFps: timing.displayHz,
            bitrate: bitrateMbps * 1_000_000, codec: codec, hdr: hdr,
            lowLatency: useOptionalVideo,
            keyframeIntervalNs: useOptionalVideo ? 4_000_000_000 : 1_000_000_000,
            opticalEvidenceSession: opticalClaim.configuration)
        let producerID = ObjectIdentifier(prod)
        installGate(on: prod)
        resetAccounting(useOptionalVideo: useOptionalVideo, source: source)
        if useOptionalVideo && !beginMediaRecovery(generation: epoch) {
            downgradeToReliable(reason: "media recovery initialization failed")
            return
        }
        installProducerCallbacks(
            prod, producerID: producerID, context: context, codec: codec, hdr: hdr,
            epoch: epoch, metaVersion: metaVersion, writer: writer,
            optionalSender: useOptionalVideo ? optionalVideoSender : nil)
        frameLock.lock(); producer = prod; frameLock.unlock()
        Task { [weak self] in
            do { try await prod.start() }
            catch {
                self?.lifeQ.async {
                    guard let self, self.hooks?.isCurrentGeneration(context.generation) == true,
                          self.isCurrentProducer(producerID) else { return }
                    self.hooks?.diag("capture start failed (gen \(context.generation)): \(error.localizedDescription) → retry")
                    if !self.terminateOpticalEvidenceIfNeeded(
                        context: context, transition: .opticalFatal, reason: "capture-start"
                    ) {
                        self.hooks?.retry(context.generation)
                    }
                }
            }
        }
    }

    private func installGate(on prod: Producer) {
        prod.sendGate = { [weak self] in
            guard let self else { return true }
            self.frameLock.lock(); let active = self.udpActive; self.frameLock.unlock()
            return self.reliableGate.admits(optionalVideoActive: active)
        }
    }

    private func resetAccounting(useOptionalVideo: Bool, source: DisplayCaptureSource) {
        if !mediaLedger.advance(.reconfigured) {
            hooks?.diag("media ledger producer generation failed closed")
        }
        reliableGate.beginPipeline()
        adaptiveMbps = useOptionalVideo ? bitrateMbps : 0
        adaptiveCleanTicks = 0
        keyframeReqWindow = 0
        let backing = source.backingPixelSize()
        bppFloorMbps = max(12, Int((0.08 * Double(backing.width * backing.height)
            * Double(negotiatedFPS) / 1_000_000).rounded()))
    }

    private func installProducerCallbacks(
        _ prod: Producer,
        producerID: ObjectIdentifier,
        context: HostMediaSessionContext,
        codec: VideoCodec,
        hdr: Bool,
        epoch: UInt64,
        metaVersion: UInt8,
        writer: ReliableVideoFrameWriter,
        optionalSender: OptionalVideoSender?
    ) {
        prod.onResolution = { [weak self, weak prod] width, height in
            guard let self, let prod, self.isCurrentProducer(ObjectIdentifier(prod)) else { return }
            self.frameLock.lock(); let lowLatency = self.udpActive; self.frameLock.unlock()
            context.session.sendVideoConfig(
                width: width, height: height, codec: codec.rawValue, hdr: hdr ? "pq" : "off",
                lowLatency: lowLatency, refreshRate: self.negotiatedFPS)
        }
        prod.onError = { [weak self] message in
            self?.lifeQ.async {
                guard let self, self.hooks?.isCurrentGeneration(context.generation) == true,
                      self.isCurrentProducer(producerID) else { return }
                self.hooks?.diag("producer error (gen \(context.generation)): \(message)")
                if message.hasPrefix("fatal:") {
                    if !self.terminateOpticalEvidenceIfNeeded(
                        context: context, transition: .opticalFatal, reason: "producer-fatal"
                    ) {
                        self.hooks?.retry(context.generation)
                    }
                }
            }
        }
        optionalSender?.setDropHandler { [weak self, weak prod] in
            guard let self, let prod else { return }
            let now = DispatchTime.now().uptimeNanoseconds
            self.frameLock.lock()
            let current = self.producer === prod
            let due = now &- self.lastForcedKeyframeNs >= 400_000_000
            if due { self.lastForcedKeyframeNs = now }
            self.frameLock.unlock()
            guard current else { return }
            self.lifeQ.async {
                self.keyframeReqWindow += 1
                self.startMediaRecovery(reason: "sender_reference_drop")
            }
        }
        optionalSender?.setRate(targetBps: adaptiveMbps * 1_000_000, fps: negotiatedFPS)
        prod.onEncoded = { [weak self, weak prod] accessUnit in
            guard let self, let prod else { return }
            self.route(
                accessUnit, from: prod, context: context, epoch: epoch,
                metaVersion: metaVersion, writer: writer, optionalSender: optionalSender)
        }
    }

    func observeRoute(_ accessUnit: EncodedAccessUnit, from prod: Producer) -> (Bool, Bool, Bool) {
        frameLock.lock(); defer { frameLock.unlock() }
        let current = producer === prod
        if current { frames += 1; bytes += accessUnit.data.count }
        return (current, udpActive, recoveryPending)
    }

    func claimRecoveryAnchor(from prod: Producer) -> Bool {
        frameLock.lock()
        defer { frameLock.unlock() }
        guard producer === prod, optionalVideoSender != nil else { return false }
        udpActive = false
        recoveryPending = true
        return true
    }

    func setRecoveryRoute(active: Bool, pending: Bool) {
        frameLock.lock()
        udpActive = active
        recoveryPending = pending
        frameLock.unlock()
    }

    func consumeTelemetry() -> HostMediaTelemetrySnapshot {
        let metrics = producer?.metricsSnapshot()
        frameLock.lock()
        let outputBytes = bytes
        bytes = 0
        let active = udpActive
        let totalFrames = frames
        frameLock.unlock()
        let gate = reliableGate.snapshot(optionalVideoActive: active)
        return HostMediaTelemetrySnapshot(
            frames: totalFrames, bytes: outputBytes, metrics: metrics,
            localSendP50Ms: gate.p50Ms, localSendP95Ms: gate.p95Ms,
            localSendMaxMs: gate.maxMs, sendGateHeld: gate.held,
            hasProducer: producer != nil, activation: activation,
            adaptiveMbps: adaptiveMbps, bitrateCeilingMbps: bitrateMbps)
    }

    func adaptiveTick() {
        guard optionalVideoSender != nil, adaptiveMbps > 0, producer != nil else { return }
        let requests = keyframeReqWindow
        keyframeReqWindow = 0
        let previous = adaptiveMbps
        if requests >= 3 { adaptiveCongestionCut() }
        else if requests <= 1 {
            adaptiveCleanTicks += 1
            if adaptiveCleanTicks >= 2 {
                adaptiveMbps = min(bitrateMbps, adaptiveMbps + 4)
                adaptiveCleanTicks = 0
            }
        } else { adaptiveCleanTicks = 0 }
        applyAdaptiveTarget(previous: previous, reason: "reqs=\(requests)")
    }

    func isCurrentProducer(_ identifier: ObjectIdentifier) -> Bool {
        frameLock.lock(); defer { frameLock.unlock() }
        return producer.map(ObjectIdentifier.init) == identifier
    }
    private func adaptiveCongestionCut() {
        let floor = min(bitrateMbps, max(12, bppFloorMbps))
        adaptiveMbps = max(floor, adaptiveMbps - max(2, adaptiveMbps / 10))
        adaptiveCleanTicks = 0
    }

    private func applyAdaptiveTarget(previous: Int, reason: String) {
        guard adaptiveMbps != previous else { return }
        producer?.setBitrate(adaptiveMbps * 1_000_000)
        optionalVideoSender?.setRate(targetBps: adaptiveMbps * 1_000_000, fps: negotiatedFPS)
        hooks?.diag("adaptive bitrate \(previous)→\(adaptiveMbps)Mbps (\(reason) ceil=\(bitrateMbps))")
    }
}
