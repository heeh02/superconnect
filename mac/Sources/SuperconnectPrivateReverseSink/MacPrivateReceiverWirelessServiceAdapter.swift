import SuperconnectCore

@MainActor
protocol MacPrivateReceiverWirelessEndpointAccepting: AnyObject {
    func wirelessEndpointAvailable(_ generation: PortableListenerEndpointGeneration)
    func wirelessEndpointChanged(_ generation: PortableListenerEndpointGeneration)
    func wirelessEndpointUnavailable(_ generation: PortableListenerEndpointGeneration)
}

extension MacPrivateReceiverService: MacPrivateReceiverWirelessEndpointAccepting {}

/// Main-actor adapter for the service's existing three wireless commands. It does not start or stop
/// the service, create a listener, or retain the service beyond its caller-owned lifetime.
@MainActor
public final class MacPrivateReceiverWirelessServiceAdapter {
    private weak var target: (any MacPrivateReceiverWirelessEndpointAccepting)?

    public init(service: MacPrivateReceiverService) {
        target = service
    }

    init(target: any MacPrivateReceiverWirelessEndpointAccepting) {
        self.target = target
    }

    public func receive(_ event: MacPrivateReceiverWirelessEndpointEvent) {
        switch event {
        case .wirelessEndpointAvailable(let generation):
            target?.wirelessEndpointAvailable(generation)
        case .wirelessEndpointChanged(let generation):
            target?.wirelessEndpointChanged(generation)
        case .wirelessEndpointUnavailable(let generation):
            target?.wirelessEndpointUnavailable(generation)
        }
    }
}
