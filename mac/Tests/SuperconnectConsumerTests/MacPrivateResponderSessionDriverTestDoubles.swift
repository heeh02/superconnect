import Foundation
@testable import SuperconnectPrivateReverseSink
import SuperconnectCore

final class ResponderDriverTestLog {
    var entries = [String]()
}

final class FakeResponderTransport:
    MacPrivateResponderTransportDriving,
    MacPrivateResponderCapabilityOutboundSending {
    let log: ResponderDriverTestLog
    var autoOpen = true
    var openRequests = [(MacPrivateResponderOperationContext,
                         (MacPrivateResponderOperationCompletion<Void>) -> Void)]()
    var helloAcks = [MacPrivateResponderHelloAck]()
    var enrollmentEnvelopes = [MacPrivateResponderPairSecretEnvelope]()
    var finalAuthAcks = [MacPrivateResponderFinalAuthAck]()
    var finalHelloAcks = [MacPrivateResponderFinalHelloAck]()
    var capabilityMessages = [PortableCapabilityMessage]()
    var capabilityIntentMessages = [PortableCapabilityIntentOutbound]()
    var closeCount = 0

    init(log: ResponderDriverTestLog) { self.log = log }

    func open(
        context: MacPrivateResponderOperationContext,
        completion: @escaping (MacPrivateResponderOperationCompletion<Void>) -> Void
    ) {
        log.entries.append("open")
        openRequests.append((context, completion))
        if autoOpen { completion(.init(context: context, result: .success(()))) }
    }

    func sendHelloAck(
        _ message: MacPrivateResponderHelloAck,
        completion: @escaping (MacPrivateResponderGenerationCompletion<Void>) -> Void
    ) {
        log.entries.append("helloAck")
        helloAcks.append(message)
        completion(.init(generation: message.generation, result: .success(())))
    }

    func sendEnrollment(
        envelope: MacPrivateResponderPairSecretEnvelope,
        generation: PortableSessionGeneration,
        completion: @escaping (MacPrivateResponderGenerationCompletion<Void>) -> Void
    ) {
        log.entries.append("enrollment")
        enrollmentEnvelopes.append(envelope)
        completion(.init(generation: generation, result: .success(())))
    }

    func submitFinalAuthAck(
        _ message: MacPrivateResponderFinalAuthAck,
        completion: @escaping (MacPrivateResponderOperationCompletion<Void>) -> Void
    ) {
        log.entries.append("finalAuthAck")
        finalAuthAcks.append(message)
        completion(.init(context: message.context, result: .success(())))
    }

    func submitFinalHelloAck(
        _ message: MacPrivateResponderFinalHelloAck,
        completion: @escaping (MacPrivateResponderOperationCompletion<Void>) -> Void
    ) {
        log.entries.append("finalHelloAck")
        finalHelloAcks.append(message)
        completion(.init(context: message.context, result: .success(())))
    }

    func sendCapability(
        _ message: PortableCapabilityMessage,
        completion: @escaping (MacPrivateResponderGenerationCompletion<Void>) -> Void
    ) {
        capabilityMessages.append(message)
        let generation = openRequests.last?.0.generation
            ?? PortableSessionGeneration(rawValue: 1)!
        completion(.init(generation: generation, result: .success(())))
    }

    func sendCapabilityIntent(
        _ message: PortableCapabilityIntentOutbound,
        completion: @escaping (MacPrivateResponderGenerationCompletion<Void>) -> Void
    ) {
        capabilityIntentMessages.append(message)
        let generation = openRequests.last?.0.generation
            ?? PortableSessionGeneration(rawValue: 1)!
        completion(.init(generation: generation, result: .success(())))
    }

    func close(generation: PortableSessionGeneration) {
        log.entries.append("close")
        closeCount += 1
    }
}

final class FakeResponderTimer: MacPrivateResponderTimerDriving {
    var armed: MacPrivateResponderTimerContext?
    var callback: ((MacPrivateResponderTimerContext) -> Void)?
    var cancelled = [MacPrivateResponderTimerContext]()

    func arm(
        context: MacPrivateResponderTimerContext,
        fire: @escaping (MacPrivateResponderTimerContext) -> Void
    ) {
        armed = context
        callback = fire
    }

    func cancel(context: MacPrivateResponderTimerContext) {
        cancelled.append(context)
        if armed == context { armed = nil }
    }
}

final class FakeResponderCredentialStore: MacPrivateResponderCredentialStore {
    var read: MacPrivateResponderCredentialRead = .missing
    var writes = [(String, Data)]()
    var cancelled = [MacPrivateResponderOperationContext]()

    func load(
        context: MacPrivateResponderOperationContext,
        peer: String,
        completion: @escaping (MacPrivateResponderOperationCompletion<MacPrivateResponderCredentialRead>) -> Void
    ) {
        completion(.init(context: context, result: .success(read)))
    }

    func write(
        context: MacPrivateResponderOperationContext,
        peer: String,
        credential: Data,
        completion: @escaping (MacPrivateResponderOperationCompletion<Void>) -> Void
    ) {
        writes.append((peer, credential))
        completion(.init(context: context, result: .success(())))
    }

    func cancelWrite(context: MacPrivateResponderOperationContext) {
        cancelled.append(context)
    }
}

final class FakeResponderApproval: MacPrivateResponderEnrollmentApproving {
    var approved = true
    func requestApproval(
        context: MacPrivateResponderOperationContext,
        peer: String,
        peerEnrollmentPublicKey: Data,
        completion: @escaping (MacPrivateResponderOperationCompletion<Bool>) -> Void
    ) {
        completion(.init(context: context, result: .success(approved)))
    }
}

final class FakeResponderCrypto: MacPrivateResponderCryptography {
    let proof = Data(repeating: 0x44, count: 32)
    let challenge = Data(repeating: 0x55, count: 32)
    let mutualProof = Data(repeating: 0x66, count: 32)
    let enrollmentSecret = Data(repeating: 0x77, count: 32)
    let enrollmentEnvelope = MacPrivateResponderPairSecretEnvelope(
        encryptedSecret: Data(repeating: 0x88, count: 48),
        salt: Data(repeating: 0x89, count: 16),
        nonce: Data(repeating: 0x8a, count: 12)
    )
    let enrollmentPublicKey = Data([4]) + Data(repeating: 0x99, count: 64)
    var validProof = true

    func prepareEnrollment(
        _ request: MacPrivateResponderEnrollmentRequest,
        completion: @escaping (MacPrivateResponderOperationCompletion<MacPrivateResponderEnrollmentMaterial>) -> Void
    ) {
        completion(.init(context: request.context, result: .success(.init(
            candidateCredential: enrollmentSecret,
            challenge: challenge,
            envelope: enrollmentEnvelope,
            localEnrollmentPublicKey: enrollmentPublicKey
        ))))
    }

    func generateChallenge(
        context: MacPrivateResponderOperationContext,
        completion: @escaping (MacPrivateResponderOperationCompletion<Data>) -> Void
    ) {
        completion(.init(context: context, result: .success(challenge)))
    }

    func verifyPeerProof(
        _ request: MacPrivateResponderPeerProofRequest,
        completion: @escaping (MacPrivateResponderOperationCompletion<Bool>) -> Void
    ) {
        completion(.init(context: request.context,
                         result: .success(validProof && request.proof == proof)))
    }

    func createMutualProof(
        _ request: MacPrivateResponderMutualProofRequest,
        completion: @escaping (MacPrivateResponderOperationCompletion<Data>) -> Void
    ) {
        completion(.init(context: request.context, result: .success(mutualProof)))
    }
}

final class FakeResponderAdmission: MacPrivateResponderAdmissionDriving {
    let log: ResponderDriverTestLog
    var claims = [MacPrivateResponderOperationContext]()
    var releases = [PortableSessionAdmissionClaimID]()
    init(log: ResponderDriverTestLog) { self.log = log }

    func claim(
        context: MacPrivateResponderOperationContext,
        peer: String,
        completion: @escaping (MacPrivateResponderOperationCompletion<PortableSessionAdmissionClaimID>) -> Void
    ) {
        log.entries.append("claim")
        claims.append(context)
        completion(.init(
            context: context,
            result: .success(PortableSessionAdmissionClaimID(rawValue: 900)!)
        ))
    }

    func release(
        generation: PortableSessionGeneration,
        claim: PortableSessionAdmissionClaimID
    ) {
        log.entries.append("release")
        releases.append(claim)
    }
}

final class FakeResponderCapability: MacPrivateResponderCapabilityNegotiating {
    var outbound: ((PortableCapabilityMessage) -> Void)?
    var intentOutbound: ((PortableCapabilityIntentOutbound) -> Void)?
    var autoComplete = true
    var observedVersions = [UInt16?]()
    var received = [PortableCapabilityMessage]()
    var requests = [(MacPrivateResponderCapabilityRequest,
                     (MacPrivateResponderOperationCompletion<Void>) -> Void)]()

    func observePeerHello(
        negotiationVersion: UInt16?,
        intentNegotiationVersion: UInt16?
    ) {
        observedVersions.append(negotiationVersion)
    }

    func receive(_ message: PortableCapabilityMessage) { received.append(message) }
    func receiveIntentProfile(_ message: PortableCapabilityIntentPeerAdvertisement) {}
    func receiveIntent(_ message: PortableCapabilityIntentMessage) {}

    func commit(
        _ request: MacPrivateResponderCapabilityRequest,
        completion: @escaping (MacPrivateResponderOperationCompletion<Void>) -> Void
    ) {
        requests.append((request, completion))
        if autoComplete {
            completion(.init(context: request.context, result: .success(())))
        }
    }
}

final class FakeResponderObserver: MacPrivateResponderSessionObserving {
    var ready = 0
    var streaming = 0
    var closed = 0
    var cachedCredentialPeers = [String]()
    var fatals = [PortableSessionFatalReason]()
    func cachedCredentialAuthenticationFailed(
        generation: PortableSessionGeneration,
        peer: PortableSessionIdentity
    ) { cachedCredentialPeers.append(peer.rawValue) }
    func sessionReady(generation: PortableSessionGeneration) { ready += 1 }
    func sessionStreaming(generation: PortableSessionGeneration) { streaming += 1 }
    func sessionClosed(generation: PortableSessionGeneration) { closed += 1 }
    func sessionFatal(
        generation: PortableSessionGeneration,
        reason: PortableSessionFatalReason
    ) { fatals.append(reason) }
}
