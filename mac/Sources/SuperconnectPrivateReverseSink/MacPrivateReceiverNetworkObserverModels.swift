import Foundation
import SuperconnectCore

/// The complete public output surface of the Mac receiver path observer. It cannot emit listener,
/// socket, Session or GUI effects.
public enum MacPrivateReceiverWirelessEndpointEvent: Equatable, Sendable {
    case wirelessEndpointAvailable(PortableListenerEndpointGeneration)
    case wirelessEndpointChanged(PortableListenerEndpointGeneration)
    case wirelessEndpointUnavailable(PortableListenerEndpointGeneration)
}

enum MacPrivateReceiverNetworkPathViability: Equatable, Sendable {
    case viable
    case unavailable
}

/// One platform-monitor delivery. `sequence` identifies the delivery itself, not an interface name,
/// address or route description: two networks may expose indistinguishable visible properties.
struct MacPrivateReceiverNetworkPathObservation: Equatable, Sendable {
    let sequence: UInt64
    let viability: MacPrivateReceiverNetworkPathViability
}

protocol MacPrivateReceiverNetworkSerialOwning: AnyObject {
    func enqueue(_ operation: @escaping () -> Void)
}

protocol MacPrivateReceiverNetworkPathMonitoring: AnyObject {
    func start(handler: @escaping (MacPrivateReceiverNetworkPathObservation) -> Void)
    func cancel()
}
