import Foundation

public enum IPadSourceSessionState: Equatable, Sendable {
    case idle
    case connecting
    case authenticating(String)
    case negotiating(String)
    case ready(String)
    case streaming(String)
    case closing
    case closed
    case failed(String)
}

struct IPadSourceCleanupProbe: Equatable, Sendable {
    let artifactsEmpty: Bool
    let pendingMaterialEmpty: Bool
    let capabilityClosed: Bool
    let timerDisarmed: Bool
    let inboundQueueEmpty: Bool
}

/// Initiator/Host owner for the canonical secure session. Capture remains an App composition
/// effect; this class accepts only encoded Annex-B access units at the secure media seam.
public final class IPadSourceSession: @unchecked Sendable {
    public let sessionGeneration: UInt64
    public let streamEpoch: UInt64
    public private(set) var state: IPadSourceSessionState = .idle
    public var onState: (@Sendable (IPadSourceSessionState) -> Void)?
    public var onMediaReady: (@Sendable () -> Void)?
    public var onKeyframeRequested: (@Sendable (UInt32) -> Void)?
    public var onTerminal: (@Sendable () -> Void)?

    struct EnrollmentOpen {
        let operation: UInt64
        let peerKey: UInt64
    }

    struct WriteIdentity: Equatable {
        let generation: UInt64
        let operation: UInt64
    }

    private let lock = NSRecursiveLock()
    let transport: any IPadByteTransport
    let secureStore: any IPadPairSecretStoring
    let localPeerID: String
    let deviceName: String
    let videoConfig: IPadVideoConfig
    let reducer: IPadCanonicalSecureConnection
    let ingress: IPadStagedIngress
    let mediaRecovery: IPadSourceMediaRecoveryOwner
    let artifactOwner = IPadSessionArtifactOwner()
    var localEnrollmentPrivateKey: Data?
    var peerID = ""
    var peerName = "Receiver"
    var openOperation: UInt64 = 0
    var timer: DispatchWorkItem?
    var timerToken: UInt64 = 0
    var enrollmentOpen: EnrollmentOpen?
    var capability: IPadCanonicalCapability?
    var intentCapability: IPadCanonicalCapabilityIntent?
    var capabilityOperation: UInt64 = 0
    var peerCapabilityIntentVersion: UInt16 = 0
    var peerMediaRecoveryVersion: UInt16 = 0
    var pendingVideoWrite: WriteIdentity?
    var videoConfigWrite: WriteIdentity?
    var pendingRecoveryVideo: IPadMediaRecoveryIdentity?
    var mediaRecoveryTimer: DispatchWorkItem?
    var mediaRecoveryTimerID: UInt64 = 0
    var mediaRecoveryReason = UInt32(SC_KEYFRAME_REQUEST_REASON_UNSPECIFIED)
    var nextWriteOperation: UInt64 = 1
    var pendingInbound = [Data]()
    var pendingInboundBytes = 0
    var ready = false
    var videoConfigurationReady = false
    var nextVideoOrdinal: UInt32 = 1
    var lastCaptureTimeMS: UInt32?
    let clockStartMS: UInt64
    var terminal = false
    var failureMessage: String?
    var terminalConnectionFailure: IPadSourceConnectionFailure?
    var transportCancelRequested = false
    var failing = false

    public init(
        transport: any IPadByteTransport,
        secureStore: any IPadPairSecretStoring,
        localPeerID: String,
        deviceName: String,
        videoConfig: IPadVideoConfig,
        streamEpoch: UInt64? = nil,
        generation: UInt64? = nil
    ) throws {
        let identity = Data(localPeerID.utf8)
        let name = Data(deviceName.utf8)
        guard !identity.isEmpty, identity.count <= 128, !name.isEmpty, name.count <= 128 else {
            throw IPadSessionError.invalidConfiguration
        }
        guard videoConfig.width > 0, videoConfig.height > 0, videoConfig.refreshRate > 0 else {
            throw IPadSessionError.invalidConfiguration
        }
        var rawGeneration = try generation.map { $0 } ?? Self.randomGeneration()
        guard rawGeneration != 0 else { throw IPadSessionError.invalidConfiguration }
        let rawStreamEpoch = try streamEpoch.map { $0 } ?? Self.randomStreamEpoch()
        guard rawStreamEpoch != 0 else { throw IPadSessionError.invalidConfiguration }
        let privateKey = try IPadCanonicalAuth.randomBytes(count: 32)
        let publicKey = try IPadCanonicalAuth.publicKey(privateScalar: privateKey)
        self.transport = transport
        self.secureStore = secureStore
        self.localPeerID = localPeerID
        self.deviceName = deviceName
        self.videoConfig = videoConfig
        sessionGeneration = rawGeneration
        self.streamEpoch = rawStreamEpoch
        clockStartMS = Self.monotonicMilliseconds()
        reducer = try IPadCanonicalSecureConnection(
            generation: rawGeneration,
            localIdentity: localPeerID,
            side: UInt32(SC_SESSION_SIDE_INITIATOR),
            mediaRole: UInt32(SC_SESSION_MEDIA_ROLE_HOST)
        )
        ingress = IPadStagedIngress(generation: rawGeneration)
        mediaRecovery = try IPadSourceMediaRecoveryOwner(generation: rawStreamEpoch)
        localEnrollmentPrivateKey = privateKey
        artifactOwner.replace(publicKey, at: 1)
        transport.onBytes = { [weak self] in self?.receive($0) }
        transport.onState = { [weak self] in self?.transportState($0) }
        rawGeneration = 0
    }

    deinit {
        transport.cancel()
        clearSensitiveState()
    }

    public func start() {
        withLock {
            guard !terminal, state == .idle else { return }
            publish(.connecting)
            do { try execute(reducer.apply(type: UInt32(SC_SESSION_EVENT_START))) }
            catch { fail("session start failed") }
        }
    }

    public func close() {
        withLock {
            guard !terminal else { return }
            publish(.closing)
            drive(UInt32(SC_SESSION_EVENT_CLOSE_REQUESTED))
        }
    }

    /// Returns false without calling the transport unless the canonical session is Ready/Streaming.
    public func sendVideo(
        _ payload: Data, keyframe: Bool = false, captureTimeMS: UInt32? = nil
    ) -> Bool {
        withLock {
            guard !terminal, ready, videoConfigurationReady, pendingVideoWrite == nil,
                  !payload.isEmpty, Self.isAnnexB(payload),
                  state == .ready(peerName) || state == .streaming(peerName) else { return false }
            do {
                guard nextVideoOrdinal != 0 else {
                    fail("video identity exhausted")
                    return false
                }
                let ordinal = nextVideoOrdinal
                nextVideoOrdinal = ordinal == UInt32.max ? 0 : ordinal + 1
                let recovery = keyframe
                    ? try prepareMediaRecoveryAnchor(sourceFrameID: UInt64(ordinal)) : nil
                guard let timestamp = nextCaptureTime(captureTimeMS) else {
                    fail("video capture timestamp exhausted")
                    return false
                }
                let metadata = try IPadCoreABI.encodeVideoAccessUnitMetadata(.init(
                    isKeyframe: keyframe,
                    sourceFrameID: ordinal,
                    captureTimeMS: timestamp,
                    accessUnitSeq: ordinal,
                    streamEpoch: streamEpoch
                ))
                var media = metadata
                media.append(payload)
                let outbound: Data
                if let recovery {
                    var transaction = try reducer.sealFrame(
                        channel: 0,
                        flags: 0,
                        payload: recovery.controlPayload
                    )
                    let videoFrame = try reducer.sealFrame(
                        channel: 1, flags: 1, payload: media)
                    transaction.append(videoFrame)
                    outbound = transaction
                } else {
                    outbound = try reducer.sealFrame(
                        channel: 1, flags: keyframe ? 1 : 0, payload: media)
                }
                let identity = try allocateWrite()
                let recoveryIdentity = recovery?.identity
                pendingVideoWrite = identity
                pendingRecoveryVideo = recoveryIdentity
                transport.send(outbound) { [weak self] success in
                    self?.withLock {
                        guard let self, !self.terminal,
                              self.pendingVideoWrite == identity else { return }
                        self.pendingVideoWrite = nil
                        guard success else {
                            self.pendingRecoveryVideo = nil
                            self.fail("video send failed")
                            return
                        }
                        if let recoveryIdentity,
                           self.pendingRecoveryVideo == recoveryIdentity {
                            self.pendingRecoveryVideo = nil
                            do {
                                try self.executeMediaRecovery(
                                    self.mediaRecovery.localSubmitted(recoveryIdentity))
                            } catch {
                                self.fail("media recovery local submission failed")
                                return
                            }
                        }
                        if self.state == .ready(self.peerName) {
                            self.drive(UInt32(SC_SESSION_EVENT_STREAMING_STARTED))
                        } else if self.state != .streaming(self.peerName) {
                            self.fail("video completion arrived outside streaming")
                        }
                    }
                }
                return true
            } catch {
                fail("video frame rejected")
                return false
            }
        }
    }

    var cleanupProbeForTesting: IPadSourceCleanupProbe {
        withLock {
            .init(
                artifactsEmpty: artifactOwner.isEmpty && localEnrollmentPrivateKey == nil,
                pendingMaterialEmpty: enrollmentOpen == nil
                    && pendingVideoWrite == nil
                    && pendingRecoveryVideo == nil,
                capabilityClosed: capability == nil,
                timerDisarmed: timer == nil
                    && timerToken == 0
                    && mediaRecoveryTimer == nil
                    && mediaRecoveryTimerID == 0,
                inboundQueueEmpty: pendingInbound.isEmpty
            )
        }
    }

    var connectionFailureForRecovery: IPadSourceConnectionFailure? {
        withLock { terminalConnectionFailure }
    }

    func execute(_ effects: [IPadSecureConnectionEffect]) throws {
        for effect in effects {
            guard !terminal else { return }
            switch effect {
            case .session(let value): try executeSession(value)
            case .prepareRecord(let operation):
                defer { clearSensitiveState() }
                let next = try reducer.recordMaterialPrepared(
                    operation: operation,
                    secret: artifactOwner.artifact(.activeSecret),
                    responder: artifactOwner.artifact(.responderChallenge),
                    initiator: artifactOwner.artifact(.initiatorChallenge)
                )
                try execute(next)
            case .activateRecords(let operation):
                try execute(reducer.recordsActivated(operation: operation, success: true))
            case .disposeRecords: clearSensitiveState()
            }
        }
        if transportCancelRequested {
            transportCancelRequested = false
            transport.cancel()
        }
    }

    private func executeSession(_ effect: IPadSessionEffect) throws {
        switch Int(effect.type) {
        case SC_SESSION_EFFECT_OPEN_TRANSPORT:
            guard openOperation == 0, effect.operation != 0 else {
                throw IPadSessionError.malformedCoreOutput
            }
            openOperation = effect.operation
            transport.start()
        case SC_SESSION_EFFECT_ARM_HANDSHAKE_TIMER: arm(effect.timerToken)
        case SC_SESSION_EFFECT_CANCEL_HANDSHAKE_TIMER: cancel(effect.timerToken)
        case SC_SESSION_EFFECT_SEND_HELLO: try sendHello(effect)
        case SC_SESSION_EFFECT_LOAD_CREDENTIAL: try loadCredential(effect)
        case SC_SESSION_EFFECT_OPEN_ENROLLMENT:
            guard effect.operation != 0, effect.peerEnrollmentKey != 0,
                  localEnrollmentPrivateKey != nil else {
                throw IPadSessionError.malformedCoreOutput
            }
            enrollmentOpen = .init(operation: effect.operation, peerKey: effect.peerEnrollmentKey)
        case SC_SESSION_EFFECT_CREATE_AUTH_PROOF: try createAuthProof(effect)
        case SC_SESSION_EFFECT_SEND_AUTH: try sendAuth(effect)
        case SC_SESSION_EFFECT_VERIFY_MUTUAL_PROOF: try verifyMutualProof(effect)
        case SC_SESSION_EFFECT_WRITE_CREDENTIAL: writeCredential(effect)
        case SC_SESSION_EFFECT_CANCEL_CREDENTIAL_WRITE: clearSensitiveState()
        case SC_SESSION_EFFECT_COMMIT_CAPABILITIES: try beginCapabilities(effect)
        case SC_SESSION_EFFECT_NOTIFY_READY: try notifyReady()
        case SC_SESSION_EFFECT_NOTIFY_STREAMING: publish(.streaming(peerName))
        case SC_SESSION_EFFECT_CLOSE_TRANSPORT: transportCancelRequested = true
        case SC_SESSION_EFFECT_NOTIFY_CLOSED: settle(.closed)
        case SC_SESSION_EFFECT_RELEASE_ADMISSION: break
        case SC_SESSION_EFFECT_NOTIFY_FATAL:
            settle(.failed(failureMessage ?? "session fatal \(effect.fatalReason)"))
            transportCancelRequested = true
        default: throw IPadSessionError.malformedCoreOutput
        }
    }

    private func arm(_ token: UInt64) {
        guard token != 0, timer == nil else { return fail("invalid session timer") }
        timerToken = token
        let item = DispatchWorkItem { [weak self] in self?.withLock {
            guard let self, !self.terminal, self.timerToken == token else { return }
            self.timer = nil; self.timerToken = 0
            self.drive(UInt32(SC_SESSION_EVENT_TIMER_FIRED)) {
                $0.presence |= IPadCanonicalSession.Field.timer; $0.timer_token = token
            }
        } }
        timer = item
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 30, execute: item)
    }

    private func cancel(_ token: UInt64) {
        guard timerToken == token else { return }
        timer?.cancel(); timer = nil; timerToken = 0
    }

    func drive(
        _ type: UInt32, configure: (inout ScSessionEventV1) -> Void = { _ in }
    ) {
        guard !terminal else { return }
        do { try execute(reducer.apply(type: type, configure: configure)) }
        catch { fail("session reducer rejected platform completion") }
    }

    func fail(_ message: String) {
        guard !terminal else { return }
        failureMessage = message
        guard !failing else { settle(.failed(message)); transport.cancel(); return }
        failing = true
        do { try execute(reducer.apply(type: UInt32(SC_SESSION_EVENT_TRANSPORT_FAILED))) }
        catch { settle(.failed(message)); transport.cancel() }
        failing = false
        if !terminal { settle(.failed(message)); transport.cancel() }
    }

    func settle(_ next: IPadSourceSessionState) {
        guard !terminal else { return }
        terminal = true; ready = false
        timer?.cancel(); timer = nil; timerToken = 0
        mediaRecoveryTimer?.cancel(); mediaRecoveryTimer = nil
        mediaRecoveryTimerID = 0
        ingress.cancel()
        pendingInbound.removeAll(keepingCapacity: false); pendingInboundBytes = 0
        capability?.close(); capability = nil
        intentCapability?.close(); intentCapability = nil; capabilityOperation = 0
        pendingVideoWrite = nil; videoConfigWrite = nil
        pendingRecoveryVideo = nil
        videoConfigurationReady = false; enrollmentOpen = nil
        clearSensitiveState()
        publish(next); onTerminal?()
    }

    private func clearSensitiveState() {
        artifactOwner.clear()
        if var value = localEnrollmentPrivateKey {
            ipadZeroize(&value); localEnrollmentPrivateKey = nil
        }
    }

    func publish(_ next: IPadSourceSessionState) {
        state = next; onState?(next)
    }

    func allocateWrite() throws -> WriteIdentity {
        guard nextWriteOperation != UInt64.max else { throw IPadSessionError.invalidConfiguration }
        let identity = WriteIdentity(generation: sessionGeneration, operation: nextWriteOperation)
        nextWriteOperation += 1
        return identity
    }

    func withLock<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock(); defer { lock.unlock() }; return try body()
    }

    private static func randomGeneration() throws -> UInt64 {
        var bytes = try IPadCanonicalAuth.randomBytes(count: 8)
        defer { ipadZeroize(&bytes) }
        var value = bytes.withUnsafeBytes { $0.loadUnaligned(as: UInt64.self) }
        value &= UInt64(UInt32.max)
        return value == 0 ? 1 : value
    }

    private static func randomStreamEpoch() throws -> UInt64 {
        var bytes = try IPadCanonicalAuth.randomBytes(count: 8)
        defer { ipadZeroize(&bytes) }
        let value = bytes.withUnsafeBytes { $0.loadUnaligned(as: UInt64.self) }
        return value == 0 ? 1 : value
    }

    private static func monotonicMilliseconds() -> UInt64 {
        DispatchTime.now().uptimeNanoseconds / 1_000_000
    }

    private func nextCaptureTime(_ supplied: UInt32?) -> UInt32? {
        let elapsed = Self.monotonicMilliseconds() - clockStartMS
        let candidate = supplied ?? (elapsed <= UInt64(UInt32.max) ? UInt32(elapsed) : nil)
        guard let candidate else { return nil }
        guard let previous = lastCaptureTimeMS else {
            lastCaptureTimeMS = candidate
            return candidate
        }
        guard previous != UInt32.max else { return nil }
        let value = max(candidate, previous + 1)
        lastCaptureTimeMS = value
        return value
    }

    private static func isAnnexB(_ value: Data) -> Bool {
        value.starts(with: Data([0, 0, 0, 1])) || value.starts(with: Data([0, 0, 1]))
    }
}
