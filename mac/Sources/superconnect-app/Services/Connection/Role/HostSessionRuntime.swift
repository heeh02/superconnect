import Foundation
import SuperconnectCore
import SuperconnectMacPlatform

struct HostSessionConfiguration {
    let generation: Int
    let projectionRequestRevision: UInt64
    let host: String
    let port: UInt16
    let avoidVirtualInterfaces: Bool
    let lowLatencyEnabled: Bool
    let pairingToken: String?
    let projectionIntent: ProjectionIntent
}

/// Owns the reliable transport and Session callback lifetime. It never owns display/producer state;
/// callbacks cross the boundary through typed hooks and are serialized onto the supplied life queue.
final class HostSessionRuntime: @unchecked Sendable {
    struct Hooks {
        let isCurrent: (Int, Session) -> Bool
        let connected: (Session, Int, UInt64, ProjectionIntent) -> Void
        let capsUpdated: ([String: Any]?, Int) -> Void
        let input: (Data, InputPolicy, Int) -> Void
        let inputReset: (String, Int) -> Void
        let text: (String, InputPolicy, Int) -> Void
        let keyframeRequested: (String?) -> Void
        let probeAcknowledged: (UInt32) -> Void
        let optionalVideoUnavailable: () -> Void
        let anchorAccepted: (UInt64, UInt32) -> Void
        let recoveryAccepted: (MediaRecoveryControl) -> Void
        let recoveryOutput: (MediaRecoveryControl) -> Void
        let rtt: (Double, Int, Session) -> Void
        let receiverProgress: (ReceiverProgress, UInt64, Int, Session) -> Void
        let failed: (String, Int) -> Void
        let closed: (Int) -> Void
    }

    private let lifeQ: DispatchQueue
    private let pairingRuntime: MacPairingRuntimeContext
    private let commercialDirectionAdmission: MacCommercialDirectionAdmission
    private(set) var transport: TcpTransport?
    private(set) var session: Session?
    private(set) var handshaked = false

    init(
        lifeQ: DispatchQueue,
        pairingRuntime: MacPairingRuntimeContext,
        commercialDirectionAdmission: MacCommercialDirectionAdmission
    ) {
        self.lifeQ = lifeQ
        self.pairingRuntime = pairingRuntime
        self.commercialDirectionAdmission = commercialDirectionAdmission
    }

    func open(_ config: HostSessionConfiguration, hooks: Hooks) {
        let transport = TcpTransport(
            host: config.host, port: config.port,
            avoidVirtualInterfaces: config.avoidVirtualInterfaces,
            lowLatency: config.lowLatencyEnabled && config.avoidVirtualInterfaces)
        let session = Session(
            transport: transport,
            role: "mac",
            localIdentity: pairingRuntime.localIdentity,
            secretStore: pairingRuntime.pairSecretStore,
            supportedMediaRoles: [.source],
            desiredMediaRole: .source,
            projectionMode: config.projectionIntent.mode,
            udpVideoVersion: config.lowLatencyEnabled && config.avoidVirtualInterfaces
                ? OptionalVideoDriver.wireVersion : 0,
            authorizedCapabilities: ProductCapabilityDriver.authorization(for: config.projectionIntent),
            capabilityIntentProductProfile: ProductCapabilityDriver.capabilityIntentProfile(),
            collaborationIntent: .init(projectionIntent: config.projectionIntent)
        )
        session.pairingToken = config.pairingToken
        session.peerIsLoopback = TcpTransport.isLoopback(config.host)
        self.transport = transport
        self.session = session
        handshaked = false
        let generation = config.generation
        let inputPolicy = config.projectionIntent.inputPolicy

        session.onConnected = { [weak self, weak session] in
            guard let self, let session else { return }
            self.lifeQ.async {
                guard hooks.isCurrent(generation, session) else { return }
                guard self.admitConnectedPeer(
                    peerPlatform: session.peerPlatform,
                    peerRole: session.peerAcceptedMediaRole
                ) else {
                    hooks.failed("commercial_direction_unauthorized", generation)
                    return
                }
                hooks.connected(
                    session, generation, config.projectionRequestRevision,
                    config.projectionIntent
                )
            }
        }
        session.onCapsUpdate = { [weak self] caps in
            self?.lifeQ.async { hooks.capsUpdated(caps, generation) }
        }
        session.onInput = { data in hooks.input(data, inputPolicy, generation) }
        session.onInputReset = { reason in hooks.inputReset(reason, generation) }
        session.onText = { text in hooks.text(text, inputPolicy, generation) }
        session.onRequestKeyframe = hooks.keyframeRequested
        session.onUdpProbeAck = { [weak self] token in
            self?.lifeQ.async { hooks.probeAcknowledged(token) }
        }
        session.onUdpUnavailable = { [weak self] in
            self?.lifeQ.async { hooks.optionalVideoUnavailable() }
        }
        session.onAnchorAccepted = { [weak self, weak session] high, low, sourceFrameID in
            guard let self, let session else { return }
            self.lifeQ.async {
                guard hooks.isCurrent(generation, session) else { return }
                hooks.anchorAccepted((UInt64(high) << 32) | UInt64(low), sourceFrameID)
            }
        }
        session.onRecoveryAnchorAccepted = { [weak self, weak session] control in
            guard let self, let session else { return }
            self.lifeQ.async {
                guard hooks.isCurrent(generation, session) else { return }
                hooks.recoveryAccepted(control)
            }
        }
        session.onRecoveryAnchorOutput = { [weak self, weak session] control in
            guard let self, let session else { return }
            self.lifeQ.async {
                guard hooks.isCurrent(generation, session) else { return }
                hooks.recoveryOutput(control)
            }
        }
        session.onRTT = { [weak self, weak session] rtt in
            guard let self, let session else { return }
            self.lifeQ.async { hooks.rtt(rtt, generation, session) }
        }
        session.onReceiverProgress = { [weak self, weak session] progress in
            guard let self, let session else { return }
            let now = DispatchTime.now().uptimeNanoseconds
            self.lifeQ.async { hooks.receiverProgress(progress, now, generation, session) }
        }
        session.onError = { [weak self] message in
            self?.lifeQ.async { hooks.failed(message, generation) }
        }
        session.onClosed = { [weak self] in
            self?.lifeQ.async { hooks.closed(generation) }
        }
        session.start()
    }

    @discardableResult
    func admitConnectedPeer(peerPlatform: String?, peerRole: MediaRole?) -> Bool {
        guard commercialDirectionAdmission.allowsSource(
            peerPlatform: peerPlatform,
            peerRole: peerRole
        ) else { return false }
        handshaked = true
        return true
    }

    func teardown() -> TcpTransport? {
        handshaked = false
        let oldTransport = transport
        transport = nil
        session = nil
        return oldTransport
    }

    func sendPingIfHandshaked() {
        if handshaked { session?.sendPing() }
    }
}
