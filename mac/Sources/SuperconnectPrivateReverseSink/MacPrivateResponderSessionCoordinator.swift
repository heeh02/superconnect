import Foundation
import SuperconnectCore

public enum MacPrivateResponderSessionCoordinatorError: Error, Equatable, Sendable {
    case generationMismatch
    case nonResponderSession
    case capabilityMismatch
    case capabilityAlreadyBound
}

public enum MacPrivateResponderSessionCoordinatorFailureReason: Error, Equatable, Sendable {
    case notStarted
    case sessionNotReady
    case sessionTerminal
    case postReadyControl
    case wire(MacPrivateSessionControlWireFailureReason)
    case secureIngress(MacReceiverWireIngressFailure)
    case capabilitySend(String)
    case released
}

public struct MacPrivateResponderSessionCoordinatorFailure: Error, Equatable, Sendable {
    public let context: MacPrivateSessionControlWireContext
    public let reason: MacPrivateResponderSessionCoordinatorFailureReason

    public init(
        context: MacPrivateSessionControlWireContext,
        reason: MacPrivateResponderSessionCoordinatorFailureReason
    ) {
        self.context = context
        self.reason = reason
    }
}

/// Owner-scoped ingress adapter between strict CONTROL decoding and the responder Session reducer.
/// It owns no socket, crypto, credential, capability, admission, media, UI, timer, or reducer logic.
/// The injected Session driver remains the sole semantic state owner; this type only preserves the
/// owner/wire/session generation fence and routes validated handshake commands into typed APIs.
public final class MacPrivateResponderSessionCoordinator: @unchecked Sendable {
    private enum State {
        case idle
        case active
        case failed(MacPrivateResponderSessionCoordinatorFailure)
        case released
    }

    public let context: MacPrivateSessionControlWireContext
    private let session: MacPrivateResponderSessionDriver
    private let wire: MacPrivateSessionControlWireDriver
    private let capability: any MacPrivateResponderCapabilityNegotiating
    private let capabilityOutbound: any MacPrivateResponderCapabilityOutboundSending
    private let lock = NSRecursiveLock()
    private var state: State = .idle

    public init(
        context: MacPrivateSessionControlWireContext,
        session: MacPrivateResponderSessionDriver,
        capability: any MacPrivateResponderCapabilityNegotiating,
        capabilityOutbound: any MacPrivateResponderCapabilityOutboundSending
    ) throws {
        guard session.configuration.generation == context.sessionGeneration else {
            throw MacPrivateResponderSessionCoordinatorError.generationMismatch
        }
        guard session.configuration.side == .responder else {
            throw MacPrivateResponderSessionCoordinatorError.nonResponderSession
        }
        guard session.capability === capability else {
            throw MacPrivateResponderSessionCoordinatorError.capabilityMismatch
        }
        guard capability.outbound == nil, capability.intentOutbound == nil else {
            throw MacPrivateResponderSessionCoordinatorError.capabilityAlreadyBound
        }
        self.context = context
        self.session = session
        self.capability = capability
        self.capabilityOutbound = capabilityOutbound
        wire = MacPrivateSessionControlWireDriver(context: context)
        capability.outbound = { [weak self] message in self?.sendCapability(message) }
        capability.intentOutbound = { [weak self] message in self?.sendCapabilityIntent(message) }
    }

    public func start() {
        withLock {
            guard case .idle = state else { return }
            state = .active
            session.start()
        }
    }

    public func receive(
        _ frame: MacReceiverWireFrame
    ) -> Result<MacPrivateSessionControlEvent, MacPrivateResponderSessionCoordinatorFailure> {
        withLock {
            switch state {
            case .idle:
                return fail(.notStarted, notifySession: true)
            case .failed(let failure):
                return .failure(failure)
            case .released:
                return .failure(.init(context: context, reason: .released))
            case .active:
                break
            }

            guard let phase = session.phase() else {
                return fail(.sessionTerminal, notifySession: true)
            }
            switch phase {
            case .transport, .idle:
                return fail(.sessionNotReady, notifySession: true)
            case .closing, .closed, .fatal:
                return fail(.sessionTerminal, notifySession: false)
            case .ready, .streaming:
                return .failure(.init(context: context, reason: .postReadyControl))
            default:
                break
            }

            switch wire.receive(frame) {
            case .failure(let failure):
                return fail(.wire(failure.reason), notifySession: true)
            case .success(let tagged):
                guard tagged.context == context else {
                    return fail(.wire(.staleSessionGeneration), notifySession: true)
                }
                switch tagged.event {
                case .peerHello(let hello):
                    capability.observePeerHello(
                        negotiationVersion: hello.capabilityNegotiationVersion,
                        intentNegotiationVersion: hello.capabilityIntentNegotiationVersion
                    )
                    session.receiveHello(
                        peer: hello.identity.rawValue,
                        authVersion: hello.authVersion,
                        recordVersion: hello.recordVersion,
                        peerEnrollmentPublicKey: hello.peerEnrollmentPublicKey
                    )
                case .peerAuth(let auth):
                    session.receivePeerAuth(
                        proof: auth.proof,
                        peerChallenge: auth.peerChallenge
                    )
                case .capability(let message):
                    capability.receive(message)
                case .capabilityIntentProfile(let message):
                    capability.receiveIntentProfile(message)
                case .capabilityIntent(let message):
                    capability.receiveIntent(message)
                }
                detachCapabilityIfReady()
                return .success(tagged.event)
            }
        }
    }

    /// Opens at most one raw socket frame through the responder's Rust-owned secure connection.
    /// The caller must route the returned frame before asking for `pushBuffered()`.
    public func push(
        _ bytes: Data
    ) -> Result<[MacReceiverWireFrame], MacPrivateResponderSessionCoordinatorFailure> {
        withLock {
            switch state {
            case .active: break
            case .idle: return fail(.notStarted, notifySession: true)
            case .failed(let failure): return .failure(failure)
            case .released: return .failure(.init(context: context, reason: .released))
            }
            do {
                return .success(try session.push(bytes).map(Self.decode))
            } catch let failure as MacReceiverWireIngressFailure {
                return fail(.secureIngress(failure), notifySession: true)
            } catch {
                return fail(.secureIngress(.frameDecoderFailure), notifySession: true)
            }
        }
    }

    /// Exposes the next coalesced frame only after the connection owner has observed the prior
    /// frame and the responder driver reports all resulting effects complete.
    public func pushBuffered(
    ) -> Result<[MacReceiverWireFrame], MacPrivateResponderSessionCoordinatorFailure> {
        withLock {
            switch state {
            case .active: break
            case .idle: return fail(.notStarted, notifySession: true)
            case .failed(let failure): return .failure(failure)
            case .released: return .failure(.init(context: context, reason: .released))
            }
            do {
                return .success(try session.pushBuffered().map(Self.decode))
            } catch let failure as MacReceiverWireIngressFailure {
                return fail(.secureIngress(failure), notifySession: true)
            } catch {
                return fail(.secureIngress(.frameDecoderFailure), notifySession: true)
            }
        }
    }

    func whenIngressReady(_ completion: @escaping () -> Void) {
        session.whenIngressReady(completion)
    }

    public func streamingStarted() {
        withLock {
            guard case .active = state else { return }
            session.streamingStarted()
        }
    }

    /// Typed, lock-protected phase fact for the owner registry's handshake/media classifier.
    public func phase() -> PortableSessionPhase? {
        withLock { session.phase() }
    }

    public func release() {
        withLock {
            switch state {
            case .released: return
            case .idle, .active, .failed:
                state = .released
            }
            capability.outbound = nil
            capability.intentOutbound = nil
            wire.release()
            session.transportClosed()
        }
    }

    public func transportFailed() {
        withLock {
            let _: Result<Void, MacPrivateResponderSessionCoordinatorFailure> =
                fail(.sessionTerminal, notifySession: true)
        }
    }

    private func fail<Value>(
        _ reason: MacPrivateResponderSessionCoordinatorFailureReason,
        notifySession: Bool
    ) -> Result<Value, MacPrivateResponderSessionCoordinatorFailure> {
        if case .failed(let existing) = state { return .failure(existing) }
        if case .released = state {
            return .failure(.init(context: context, reason: .released))
        }
        let failure = MacPrivateResponderSessionCoordinatorFailure(
            context: context,
            reason: reason
        )
        state = .failed(failure)
        capability.outbound = nil
        capability.intentOutbound = nil
        wire.release()
        if notifySession { session.transportFailed() }
        return .failure(failure)
    }

    private func withLock<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    private func sendCapability(_ message: PortableCapabilityMessage) {
        capabilityOutbound.sendCapability(message) { [weak self] completion in
            self?.withLock {
                guard let self, case .active = self.state else { return }
                guard completion.generation == self.context.sessionGeneration else {
                    let _: Result<Void, MacPrivateResponderSessionCoordinatorFailure> =
                        self.fail(.capabilitySend("stale_session_generation"), notifySession: true)
                    return
                }
                if case .failure(let failure) = completion.result {
                    let _: Result<Void, MacPrivateResponderSessionCoordinatorFailure> =
                        self.fail(.capabilitySend(failure.code), notifySession: true)
                }
            }
        }
    }

    private static func decode(
        _ inbound: PortableSecureInboundFrame
    ) throws -> MacReceiverWireFrame {
        if inbound.frame.channel == Channel.control.rawValue, inbound.control == nil {
            throw MacReceiverWireIngressFailure.controlClassificationRequired
        }
        return try MacReceiverWireFrame.validated(inbound.frame)
    }

    private func sendCapabilityIntent(_ message: PortableCapabilityIntentOutbound) {
        capabilityOutbound.sendCapabilityIntent(message) { [weak self] completion in
            self?.withLock {
                guard let self, case .active = self.state else { return }
                guard completion.generation == self.context.sessionGeneration else {
                    let _: Result<Void, MacPrivateResponderSessionCoordinatorFailure> =
                        self.fail(.capabilitySend("stale_session_generation"), notifySession: true)
                    return
                }
                if case .failure(let failure) = completion.result {
                    let _: Result<Void, MacPrivateResponderSessionCoordinatorFailure> =
                        self.fail(.capabilitySend(failure.code), notifySession: true)
                }
            }
        }
    }

    private func detachCapabilityIfReady() {
        guard let phase = session.phase(), phase == .ready || phase == .streaming else { return }
        capability.outbound = nil
        capability.intentOutbound = nil
    }
}
