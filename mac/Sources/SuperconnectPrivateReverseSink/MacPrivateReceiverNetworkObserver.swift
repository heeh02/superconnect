import Foundation
import SuperconnectCore

final class DispatchPrivateReceiverNetworkSerialOwner:
    MacPrivateReceiverNetworkSerialOwning {
    let queue: DispatchQueue

    init(queue: DispatchQueue) {
        self.queue = queue
    }

    func enqueue(_ operation: @escaping () -> Void) {
        queue.async(execute: DispatchWorkItem(block: operation))
    }
}

/// A one-lifetime, single-owner projection from platform path facts to portable listener endpoint
/// generations. The observer deliberately does not know endpoint addresses, sockets or Session.
public final class MacPrivateReceiverNetworkObserver {
    public typealias EventHandler = (MacPrivateReceiverWirelessEndpointEvent) -> Void

    private enum Lifecycle {
        case idle
        case running
        case stopped
    }

    private let owner: any MacPrivateReceiverNetworkSerialOwning
    private let monitor: any MacPrivateReceiverNetworkPathMonitoring
    private let onEvent: EventHandler
    private var lifecycle: Lifecycle = .idle
    private var latestObservationSequence: UInt64 = 0
    private var endpointWasViable = false
    /// Zero is the exhausted sentinel and is never emitted.
    private var nextEndpointGenerationRaw: UInt64

    /// Creates an instance-owned serial queue and `NWPathMonitor`. Event delivery occurs on that
    /// queue; callers decide how to cross into their UI owner.
    public convenience init(onEvent: @escaping EventHandler) {
        let queue = DispatchQueue(
            label: "superconnect.private.receiver.network-observer",
            qos: .userInitiated,
            autoreleaseFrequency: .workItem
        )
        self.init(
            firstEndpointGeneration: PortableListenerEndpointGeneration(rawValue: 1)!,
            owner: DispatchPrivateReceiverNetworkSerialOwner(queue: queue),
            monitor: NWPrivateReceiverNetworkPathMonitor(queue: queue),
            onEvent: onEvent
        )
    }

    init(
        firstEndpointGeneration: PortableListenerEndpointGeneration,
        owner: any MacPrivateReceiverNetworkSerialOwning,
        monitor: any MacPrivateReceiverNetworkPathMonitoring,
        onEvent: @escaping EventHandler
    ) {
        nextEndpointGenerationRaw = firstEndpointGeneration.rawValue
        self.owner = owner
        self.monitor = monitor
        self.onEvent = onEvent
    }

    /// Idempotently begins the monitor's single lifetime.
    public func start() {
        owner.enqueue { [weak self] in self?.startOwned() }
    }

    /// Idempotently terminates the observer. A stopped `NWPathMonitor` is never restarted.
    public func stop() {
        owner.enqueue { [weak self] in self?.stopOwned() }
    }

    deinit {
        // `cancel` is idempotent and also severs the monitor callback before cancelling Network.
        monitor.cancel()
    }
}

private extension MacPrivateReceiverNetworkObserver {
    func startOwned() {
        guard lifecycle == .idle else { return }
        lifecycle = .running
        monitor.start { [weak self] observation in
            self?.owner.enqueue { [weak self] in self?.receiveOwned(observation) }
        }
    }

    func stopOwned() {
        guard lifecycle != .stopped else { return }
        lifecycle = .stopped
        monitor.cancel()
    }

    func receiveOwned(_ observation: MacPrivateReceiverNetworkPathObservation) {
        guard lifecycle == .running,
              observation.sequence != 0,
              observation.sequence > latestObservationSequence else {
            return
        }
        latestObservationSequence = observation.sequence
        guard let generation = allocateEndpointGeneration() else { return }

        switch observation.viability {
        case .viable:
            let wasViable = endpointWasViable
            let event: MacPrivateReceiverWirelessEndpointEvent = wasViable
                ? .wirelessEndpointChanged(generation)
                : .wirelessEndpointAvailable(generation)
            endpointWasViable = true
            MacPrivateReceiverDiagnosticLog.event(
                wasViable ? .networkEndpointChanged : .networkEndpointAvailable
            )
            onEvent(event)
        case .unavailable:
            endpointWasViable = false
            MacPrivateReceiverDiagnosticLog.event(.networkEndpointUnavailable)
            onEvent(.wirelessEndpointUnavailable(generation))
        }
    }

    func allocateEndpointGeneration() -> PortableListenerEndpointGeneration? {
        guard nextEndpointGenerationRaw != 0,
              let generation = PortableListenerEndpointGeneration(
                rawValue: nextEndpointGenerationRaw
              ) else {
            return nil
        }
        nextEndpointGenerationRaw = nextEndpointGenerationRaw == UInt64.max
            ? 0
            : nextEndpointGenerationRaw + 1
        return generation
    }
}
