import Foundation
import SuperconnectCore

/// A single mutable byte owner for responder Session artifacts. Returning a `Data` value is a
/// short-lived bridge to an injected platform effect; terminal cleanup always reaches this same
/// storage instead of relying on Swift `Data` copy-on-write values.
final class MacPrivateResponderSensitiveBuffer {
    private var storage: [UInt8]

    init(_ value: Data) {
        storage = Array(value)
    }

    var data: Data { Data(storage) }

    var isZeroed: Bool { storage.allSatisfy { $0 == 0 } }

    func clear() {
        for index in storage.indices { storage[index] = 0 }
    }
}

/// Owns the exact SC-RECORD-v1 material tuple until Core copies it. No caller receives the
/// mutable storage; the temporary `Data` bridge is explicitly wiped after the FFI call.
final class MacPrivateResponderRecordMaterialOwner {
    private var secret: [UInt8]
    private var responderChallenge: [UInt8]
    private var initiatorChallenge: [UInt8]

    init?(
        secret: Data,
        responderChallenge: Data,
        initiatorChallenge: Data
    ) {
        guard secret.count == 32,
              responderChallenge.count == 32,
              initiatorChallenge.count == 32 else { return nil }
        self.secret = Array(secret)
        self.responderChallenge = Array(responderChallenge)
        self.initiatorChallenge = Array(initiatorChallenge)
    }

    var isZeroed: Bool {
        secret.allSatisfy { $0 == 0 }
            && responderChallenge.allSatisfy { $0 == 0 }
            && initiatorChallenge.allSatisfy { $0 == 0 }
    }

    func withData<T>(_ body: (Data, Data, Data) throws -> T) rethrows -> T {
        var secret = Data(self.secret)
        var responderChallenge = Data(self.responderChallenge)
        var initiatorChallenge = Data(self.initiatorChallenge)
        defer {
            secret.resetBytes(in: secret.indices)
            responderChallenge.resetBytes(in: responderChallenge.indices)
            initiatorChallenge.resetBytes(in: initiatorChallenge.indices)
        }
        return try body(secret, responderChallenge, initiatorChallenge)
    }

    func clear() {
        for index in secret.indices { secret[index] = 0 }
        for index in responderChallenge.indices { responderChallenge[index] = 0 }
        for index in initiatorChallenge.indices { initiatorChallenge[index] = 0 }
    }
}

/// Experimental responder-side effect executor. The Rust `PortableSecureConnectionRuntime` owns
/// Auth -> Record -> Capability -> Ready and all terminal decisions. This type only translates
/// typed effects into platform work and feeds matching completions back to that runtime.
public final class MacPrivateResponderSessionDriver {
    enum PendingKind: Equatable {
        case openTransport
        case loadCredential
        case enrollmentApproval
        case prepareEnrollment
        case generateChallenge
        case verifyPeerProof
        case claimAdmission
        case createMutualProof
        case finalAuthAck
        case finalHelloAck
        case writeCredential
        case commitCapabilities
    }

    let configuration: PortableSessionConfiguration
    let runtime: PortableSecureConnectionRuntime
    let transport: any MacPrivateResponderTransportDriving
    let timer: any MacPrivateResponderTimerDriving
    let credentialStore: any MacPrivateResponderCredentialStore
    let approval: any MacPrivateResponderEnrollmentApproving
    let cryptography: any MacPrivateResponderCryptography
    let admission: any MacPrivateResponderAdmissionDriving
    let capability: any MacPrivateResponderCapabilityCommitting
    let observer: any MacPrivateResponderSessionObserving

    let lock = NSRecursiveLock()
    var artifacts = [UInt64: MacPrivateResponderSensitiveBuffer]()
    var pairSecretEnvelopes = [UInt64: MacPrivateResponderPairSecretEnvelope]()
    var nextArtifactRaw: UInt64
    var pending = [PortableSessionOperationID: PendingKind]()
    var activeTimer: MacPrivateResponderTimerContext?
    var pendingSends = Set<UInt64>()
    var nextSendID: UInt64 = 1
    var peerIdentity: PortableSessionIdentity?
    var cachedCredentialPeer: PortableSessionIdentity?
    var cachedCredentialFailureNotified = false
    var cachedCredentialAuthenticated = false
    var responderChallengeArtifact: PortableSessionArtifactID?
    var pendingRecordMaterial: MacPrivateResponderRecordMaterialOwner?
    var artifactCleanupProbeForTesting: ((UInt64, Bool) -> Void)?
    var eventQueue = [PortableSessionEvent]()
    var drainingEvents = false
    var ingressReadyWaiters = [() -> Void]()

    public init(
        configuration: PortableSessionConfiguration,
        transport: any MacPrivateResponderTransportDriving,
        timer: any MacPrivateResponderTimerDriving,
        credentialStore: any MacPrivateResponderCredentialStore,
        approval: any MacPrivateResponderEnrollmentApproving,
        cryptography: any MacPrivateResponderCryptography,
        admission: any MacPrivateResponderAdmissionDriving,
        capability: any MacPrivateResponderCapabilityCommitting,
        observer: any MacPrivateResponderSessionObserving
    ) throws {
        guard configuration.side == .responder else {
            throw MacPrivateResponderSessionDriverError.initiatorConfigurationRejected
        }
        let (candidate, overflow) = configuration.localEnrollmentKey.rawValue
            .addingReportingOverflow(1)
        guard !overflow else {
            throw MacPrivateResponderSessionDriverError.artifactSpaceExhausted
        }
        self.configuration = configuration
        self.transport = transport
        self.timer = timer
        self.credentialStore = credentialStore
        self.approval = approval
        self.cryptography = cryptography
        self.admission = admission
        self.capability = capability
        self.observer = observer
        nextArtifactRaw = max(candidate, 1_000_000)
        runtime = try PortableSecureConnectionRuntime(configuration: configuration)
        transport.bindSecureFrameSealer { [weak self] channel, flags, plaintext in
            guard let self else { return .failure(.init("released")) }
            do {
                return .success(try self.sealFrame(
                    channel: channel,
                    flags: flags,
                    plaintext: plaintext
                ))
            } catch {
                return .failure(.init("SC-RECORD-v1 seal failed"))
            }
        }
    }

    deinit { clearSensitiveArtifacts() }

    public func start() { withLock { drive(.start) } }

    public func receiveHello(
        peer: String,
        authVersion: UInt16?,
        recordVersion: UInt16? = nil,
        peerEnrollmentPublicKey: Data?
    ) {
        withLock {
            guard (try? runtime.phase()) == .hello else { return }
            guard let identity = try? PortableSessionIdentity(peer) else {
                drive(.transportFailed)
                return
            }
            do {
                try execute(try runtime.observeRecordVersion(recordVersion.map { Int($0) }))
            } catch {
                drive(.transportFailed)
                return
            }
            let peerKey = peerEnrollmentPublicKey.flatMap(storeArtifact)
            if peerEnrollmentPublicKey != nil, peerKey == nil {
                drive(.transportFailed)
                return
            }
            peerIdentity = identity
            drive(.peerHello(
                peer: identity,
                authVersion: authVersion,
                peerEnrollmentKey: peerKey
            ))
        }
    }

    public func receivePeerAuth(proof: Data, peerChallenge: Data) {
        withLock {
            guard let snapshot = try? runtime.snapshot(),
                  snapshot.sessionPhase == .mutualAuth,
                  pending.isEmpty else { return }
            guard let proofID = storeArtifact(proof),
                  let challengeID = storeArtifact(peerChallenge) else {
                drive(.transportFailed)
                return
            }
            drive(.peerAuth(proof: proofID, peerChallenge: challengeID))
        }
    }

    public func streamingStarted() { withLock { drive(.streamingStarted) } }
    public func closeRequested() { withLock { drive(.closeRequested) } }
    public func transportClosed() { withLock { drive(.transportClosed) } }
    public func transportFailed() { withLock { drive(.transportFailed) } }

    public func snapshot() throws -> PortableSecureConnectionSnapshot {
        try withLock { try runtime.snapshot() }
    }

    /// Secure runtime snapshot exposed to the next transport integration slice.
    public func secureSnapshot() throws -> PortableSecureConnectionSnapshot {
        try snapshot()
    }

    /// Seal one application payload through the same Rust owner that opens inbound records.
    public func sealFrame(channel: UInt8, flags: UInt8, plaintext: Data) throws -> Data {
        try withLock { try runtime.sealFrame(channel: channel, flags: flags, plaintext: plaintext) }
    }

    /// Push one raw socket read through the canonical Rust frame decoder.
    public func push(_ bytes: Data) throws -> [PortableSecureInboundFrame] {
        try withLock {
            do {
                return try runtime.push(bytes)
            } catch {
                // Rust may have queued terminal dispose/close effects before reporting an
                // authentication or downgrade failure. Execute those effects before propagating
                // the error so the owner and its socket are released on the same generation.
                if let effects = try? runtime.takeEffects(), !effects.isEmpty {
                    try execute(effects)
                }
                throw error
            }
        }
    }

    /// Advance one frame coalesced behind the previous raw socket read.
    public func pushBuffered() throws -> [PortableSecureInboundFrame] {
        try withLock {
            do {
                return try runtime.pushBuffered()
            } catch {
                if let effects = try? runtime.takeEffects(), !effects.isEmpty {
                    try execute(effects)
                }
                throw error
            }
        }
    }

    /// Runs when the next inbound frame can advance safely. Capability commit deliberately remains
    /// pending while it waits for that next frame, but Auth and Record completions must finish first.
    func whenIngressReady(_ completion: @escaping () -> Void) {
        withLock {
            ingressReadyWaiters.append(completion)
            flushIngressReadyWaiters()
        }
    }

    func flushIngressReadyWaiters() {
        guard ingressCanAdvance() else { return }
        let waiters = ingressReadyWaiters
        ingressReadyWaiters.removeAll()
        for waiter in waiters { waiter() }
    }

    private func ingressCanAdvance() -> Bool {
        guard !drainingEvents, pendingSends.isEmpty else { return false }
        if pending.isEmpty { return true }
        guard pending.count == 1, pending.values.first == .commitCapabilities else { return false }
        return (try? runtime.snapshot().recordsActive) == true
    }

    public func phase() -> PortableSessionPhase? {
        withLock { try? runtime.phase() }
    }

    func withLock<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body()
    }

    func drive(_ event: PortableSessionEvent) {
        eventQueue.append(event)
        guard !drainingEvents else { return }
        drainingEvents = true
        defer {
            drainingEvents = false
            flushIngressReadyWaiters()
        }
        while !eventQueue.isEmpty {
            let next = eventQueue.removeFirst()
            do {
                try execute(runtime.apply(next))
            } catch {
                eventQueue.removeAll()
                if next != .transportFailed {
                    eventQueue.append(.transportFailed)
                }
            }
        }
    }

    func register(_ context: MacPrivateResponderOperationContext, kind: PendingKind) -> Bool {
        guard context.generation == configuration.generation,
              pending[context.operation] == nil else { return false }
        pending[context.operation] = kind
        return true
    }

    func consume<Value>(
        _ completion: MacPrivateResponderOperationCompletion<Value>,
        kind: PendingKind
    ) -> Result<Value, MacPrivateResponderPlatformError>? {
        guard completion.context.generation == configuration.generation,
              pending[completion.context.operation] == kind else { return nil }
        pending[completion.context.operation] = nil
        return completion.result
    }

    func beginSend() -> UInt64? {
        guard nextSendID != UInt64.max else { return nil }
        let value = nextSendID
        nextSendID += 1
        pendingSends.insert(value)
        return value
    }

    func consumeSend(
        _ id: UInt64,
        completion: MacPrivateResponderGenerationCompletion<Void>
    ) -> Result<Void, MacPrivateResponderPlatformError>? {
        guard completion.generation == configuration.generation,
              pendingSends.remove(id) != nil else { return nil }
        return completion.result
    }

    func context(_ effect: PortableSessionEffect) -> MacPrivateResponderOperationContext? {
        guard let operation = effect.operation else { return nil }
        return MacPrivateResponderOperationContext(
            generation: configuration.generation,
            operation: operation
        )
    }

    func storeArtifact(_ data: Data) -> PortableSessionArtifactID? {
        guard let identifier = allocateArtifactID() else { return nil }
        artifacts[identifier.rawValue] = MacPrivateResponderSensitiveBuffer(data)
        return identifier
    }

    func replaceArtifact(_ identifier: PortableSessionArtifactID, with data: Data) {
        if let previous = artifacts.removeValue(forKey: identifier.rawValue) {
            previous.clear()
        }
        artifacts[identifier.rawValue] = MacPrivateResponderSensitiveBuffer(data)
    }

    func storePairSecretEnvelope(
        _ envelope: MacPrivateResponderPairSecretEnvelope
    ) -> PortableSessionArtifactID? {
        guard let identifier = allocateArtifactID() else { return nil }
        pairSecretEnvelopes[identifier.rawValue] = envelope
        return identifier
    }

    private func allocateArtifactID() -> PortableSessionArtifactID? {
        guard nextArtifactRaw != UInt64.max,
              let identifier = PortableSessionArtifactID(rawValue: nextArtifactRaw) else {
            return nil
        }
        nextArtifactRaw += 1
        return identifier
    }

    func data(_ identifier: PortableSessionArtifactID?) -> Data? {
        guard let identifier else { return nil }
        return artifacts[identifier.rawValue]?.data
    }

    func pairSecretEnvelope(
        _ identifier: PortableSessionArtifactID?
    ) -> MacPrivateResponderPairSecretEnvelope? {
        guard let identifier else { return nil }
        return pairSecretEnvelopes[identifier.rawValue]
    }

    func peer(_ effect: PortableSessionEffect) -> PortableSessionIdentity? {
        effect.identity ?? peerIdentity
    }

    func setPendingRecordMaterial(
        secret: Data,
        responderChallenge: Data,
        initiatorChallenge: Data
    ) -> Bool {
        guard pendingRecordMaterial == nil,
              let owner = MacPrivateResponderRecordMaterialOwner(
                  secret: secret,
                  responderChallenge: responderChallenge,
                  initiatorChallenge: initiatorChallenge
              ) else { return false }
        pendingRecordMaterial = owner
        return true
    }

    func clearPendingRecordMaterial() {
        pendingRecordMaterial?.clear()
        pendingRecordMaterial = nil
    }

    func clearSensitiveArtifacts() {
        clearPendingRecordMaterial()
        responderChallengeArtifact = nil
        for key in Array(artifacts.keys) {
            removeArtifact(key)
        }
        for key in Array(pairSecretEnvelopes.keys) {
            guard let envelope = pairSecretEnvelopes.removeValue(forKey: key) else { continue }
            var encryptedSecret = envelope.encryptedSecret
            var salt = envelope.salt
            var nonce = envelope.nonce
            encryptedSecret.resetBytes(in: encryptedSecret.indices)
            salt.resetBytes(in: salt.indices)
            nonce.resetBytes(in: nonce.indices)
        }
    }

    private func removeArtifact(_ rawValue: UInt64) {
        guard let artifact = artifacts.removeValue(forKey: rawValue) else { return }
        artifact.clear()
        artifactCleanupProbeForTesting?(rawValue, artifact.isZeroed)
    }
}
