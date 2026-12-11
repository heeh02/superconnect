import Network
import UIKit

@MainActor
private protocol IPadSourceCompositionImplementing: AnyObject {
    var entryState: IPadSourceEntryState { get }
    var isActive: Bool { get }
    var discoveredReceivers: [IPadDiscoveredReceiver] { get }
    var onState: ((IPadSourceSessionState) -> Void)? { get set }
    var onReceiversChanged: (() -> Void)? { get set }
    var onFinished: (() -> Void)? { get set }
    func start(endpoint: NWEndpoint) -> Bool
    func startDiscovery()
    func stop()
    func grantDidChange()
}

/// App composition owns the grant check and the user-action-to-capture boundary.
@MainActor
final class IPadSourceCompositionOwner {
    private let access: IPadCommercialAccessGate
    private let implementation: any IPadSourceCompositionImplementing

    init(access: IPadCommercialAccessGate, secureStore: IPadPairSecretStore) {
        self.access = access
        if #available(iOS 27.0, *) {
            implementation = IPadLiveSourceComposition(access: access, secureStore: secureStore)
        } else {
            implementation = IPadUnavailableSourceComposition()
        }
    }

    var entryState: IPadSourceEntryState { implementation.entryState }
    var isActive: Bool { implementation.isActive }
    var discoveredReceivers: [IPadDiscoveredReceiver] { implementation.discoveredReceivers }

    var onState: ((IPadSourceSessionState) -> Void)? {
        get { implementation.onState }
        set { implementation.onState = newValue }
    }

    var onReceiversChanged: (() -> Void)? {
        get { implementation.onReceiversChanged }
        set { implementation.onReceiversChanged = newValue }
    }

    var onFinished: (() -> Void)? {
        get { implementation.onFinished }
        set { implementation.onFinished = newValue }
    }

    @discardableResult
    func userDidRequestSource(endpoint: NWEndpoint) -> Bool {
        guard IPadSourceEntryPolicy.allowsCapture(
            grant: access.grant, userDidTapSourceEntry: true
        ), entryState.enabled else { return false }
        return implementation.start(endpoint: endpoint)
    }

    func startDiscovery() { implementation.startDiscovery() }
    func stop() { implementation.stop() }
    func grantDidChange() { implementation.grantDidChange() }
}

@MainActor
private final class IPadUnavailableSourceComposition: IPadSourceCompositionImplementing {
    var entryState: IPadSourceEntryState { .init(visible: false, enabled: false) }
    var isActive = false
    var discoveredReceivers = [IPadDiscoveredReceiver]()
    var onState: ((IPadSourceSessionState) -> Void)?
    var onReceiversChanged: (() -> Void)?
    var onFinished: (() -> Void)?
    func start(endpoint: NWEndpoint) -> Bool { false }
    func startDiscovery() {}
    func stop() {}
    func grantDidChange() {}
}

@available(iOS 27.0, *)
@MainActor
final class IPadLiveSourceComposition: IPadSourceCompositionImplementing {
    let access: IPadCommercialAccessGate
    let secureStore: IPadPairSecretStore
    let discovery = IPadSourceReceiverDiscovery()
    let selectedEndpointID: UInt64 = 1
    var transport: IPadLocalNetworkTransport?
    var session: IPadSourceSession?
    var capture: IPadSourceCaptureOwner?
    var connectionRecovery: IPadSourceConnectionRecoveryOwner?
    var recoveryDiscoveryGeneration: UInt64?
    var recoveryAttempt: UInt64?
    var recoverySession: UInt64?
    var recoveryTimers = [UInt64: DispatchWorkItem]()
    var pathGeneration: UInt64 = 0
    var selectedEndpoint: NWEndpoint?
    var discoveredReceivers = [IPadDiscoveredReceiver]()
    var captureRequested = false
    var captureStarted = false
    var onState: ((IPadSourceSessionState) -> Void)?
    var onReceiversChanged: (() -> Void)?
    var onFinished: (() -> Void)?

    init(access: IPadCommercialAccessGate, secureStore: IPadPairSecretStore) {
        self.access = access
        self.secureStore = secureStore
        discovery.onUpdate = { [weak self] receivers in
            Task { @MainActor [weak self] in self?.discoveryUpdated(receivers) }
        }
        discovery.onPathAvailability = { [weak self] available in
            Task { @MainActor [weak self] in self?.pathAvailabilityChanged(available) }
        }
    }

    var entryState: IPadSourceEntryState {
        let policy = IPadSourceEntryPolicy.state(for: access.grant)
        return .init(
            visible: policy.visible,
            enabled: policy.enabled && selectedEndpoint == nil
        )
    }

    var isActive: Bool { selectedEndpoint != nil }

    func start(endpoint: NWEndpoint) -> Bool {
        guard IPadSourceEntryPolicy.allowsCapture(
            grant: access.grant, userDidTapSourceEntry: true
        ), selectedEndpoint == nil else { return false }
        selectedEndpoint = endpoint
        captureRequested = true
        guard startConnectionRecovery() else {
            captureRequested = false
            selectedEndpoint = nil
            return false
        }
        return true
    }

    func startDiscovery() { discovery.start() }

    func stop() {
        let activeSession = session
        let activeTransport = transport
        if let connectionRecovery {
            _ = try? connectionRecovery.userDisconnected()
        }
        connectionRecovery = nil
        recoveryDiscoveryGeneration = nil
        recoveryAttempt = nil
        recoverySession = nil
        cancelRecoveryTimers()
        selectedEndpoint = nil
        captureRequested = false
        captureStarted = false
        capture?.terminal()
        capture = nil
        session = nil
        transport = nil
        Task.detached(priority: .userInitiated) {
            activeSession?.close()
            activeTransport?.cancel()
        }
        onFinished?()
    }

    func grantDidChange() {
        if !IPadSourceEntryPolicy.state(for: access.grant).enabled {
            discovery.cancel()
            stop()
        } else {
            startDiscovery()
        }
    }

    func startCaptureIfAuthorized() {
        guard captureRequested, !captureStarted,
              IPadSourceEntryPolicy.state(for: access.grant).enabled,
              IPadSourceEntryPolicy.allowsCapture(
                  grant: access.grant, userDidTapSourceEntry: captureRequested
              ) else {
            if captureRequested { stop() }
            return
        }
        captureStarted = true
        capture?.userDidRequestCapture()
    }

    func captureFailed(_ error: Error) {
        publish(.failed("系统画面捕获失败：\(error)"))
        stop()
    }

    func publish(_ value: IPadSourceSessionState) { onState?(value) }

    func sourceDimensions() -> (
        width: Int32, height: Int32, refreshRate: Int32, videoConfig: IPadVideoConfig
    ) {
        let screen = UIScreen.main
        let width = max(1, Int32(screen.nativeBounds.width.rounded()))
        let height = max(1, Int32(screen.nativeBounds.height.rounded()))
        let refresh = max(1, Int32(screen.maximumFramesPerSecond))
        return (
            width, height, refresh,
            IPadVideoConfig(
                width: UInt32(width), height: UInt32(height), refreshRate: UInt32(refresh),
                lowLatency: true
            )
        )
    }
}
