import Foundation
import SuperconnectAppStandardComposition
import SuperconnectCore
import SuperconnectProducer

import SuperconnectPrivateMirrorPrimary
import SuperconnectPrivateUdp

/// Viability state for the optional video route. A fresh reliable session resets this to inactive;
/// probing keeps frames reliable until peer acknowledgement, and downgrade is terminal per session.
enum OptionalVideoActivation: Equatable {
    case inactive
    case probing(token: UInt32, attemptsLeft: Int)
    case arming
    case active
    case downgraded
}

extension OptionalVideoActivation {
    var observation: SessionOptionalRouteObservation {
        switch self {
        case .inactive: return .reliable
        case .probing: return .probing
        case .arming: return .awaitingReceiverOutput
        case .active: return .auxiliaryActive
        case .downgraded: return .reliableFallback
        }
    }
}

enum ProductCapabilityDriver {
    @inline(never)
    static func authorization(for intent: ProjectionIntent) -> SessionCapabilityAuthorization {
        let linked = macStandardSessionCapabilities()
        return linked.intersection(.minimum(localRole: intent.localRole, projection: intent.mode))
    }


    @inline(never)
    static func capabilityIntentProfile() -> PortableCapabilityIntentProductProfile {
        macStandardCapabilityIntentProfile()
    }
}

/// Product-composition seam for an optional video route. The GUI/session lifecycle owns only this
/// fixed surface; the concrete datagram sender is linked by the Standard target.
protocol OptionalVideoSender: AnyObject {
    func stop()
    func setRate(targetBps: Int, fps: Int)
    func setDropHandler(_ handler: @escaping () -> Void)
    func sendProbe(token: UInt32)
    func activatePendingGop()
    func setPaused(_ paused: Bool)
    func beginGop(_ completion: @escaping (_ epoch: UInt32, _ firstFrameSeq: UInt32) -> Void)
    func sendOptional(frame: Data, isKeyframe: Bool, prefix: Data)
}

extension UdpVideoSender: OptionalVideoSender {
    func sendOptional(frame: Data, isKeyframe: Bool, prefix: Data) {
        send(frame: frame, isKeyframe: isKeyframe, prefix: prefix)
    }
}

enum OptionalVideoDriver {
    static var wireVersion: UInt8 {
        UdpVideoPacket.version
    }

    static func makeSender(
        host: String,
        port: UInt16,
        avoidVirtualInterfaces: Bool,
        onFailure: @escaping (String) -> Void
    ) -> OptionalVideoSender? {
        let sender = UdpVideoSender(
            host: host,
            port: port,
            avoidVirtualInterfaces: avoidVirtualInterfaces
        )
        sender.onStateChange = { state in
            if case .failed(let error) = state { onFailure(error.localizedDescription) }
        }
        sender.start()
        return sender
    }
}

enum OptionalMirrorDisplayDriver {
    static func currentMain() throws -> DisplayCaptureSource? {
        try ExistingDisplaySource.currentMain()
    }
}

/// Owns the private driver's restore token without exposing its platform type to the GUI lifecycle.
final class OptionalPrimaryDisplayDriver {
    private let owner: PrimaryDisplayTopologyOwner
    private let lease: PrimaryDisplayTopologyOwner.Lease

    init(owner: PrimaryDisplayTopologyOwner = PrimaryDisplayTopologyOwner()) {
        self.owner = owner
        self.lease = owner.makeLease()
    }

    var hasPendingRestore: Bool {
        owner.hasPendingRestore(for: lease)
    }

    /// Only a failed restore is a repair prerequisite. A proven active lease also retains a token,
    /// but ordinary same-display network recovery must preserve that topology instead of treating it
    /// as damage and silently switching the user's primary display off.
    var requiresRestorationRepair: Bool {
        owner.requiresRestorationRepair(for: lease)
    }

    @discardableResult
    func promote(_ display: VirtualDisplay) -> PrimaryDisplayActivationState {
        Self.project(owner.promote(display, lease: lease))
    }

    @discardableResult
    func restore() -> PrimaryDisplayActivationState {
        Self.project(owner.restore(lease: lease))
    }

    private static func project(
        _ state: PrimaryDisplayTopologyState
    ) -> PrimaryDisplayActivationState {
        switch state {
        case .inactive: return .inactive
        case .active: return .active
        case .busy: return .busy
        case .promotionFailed: return .promotionFailed
        case .restorationFailed: return .restorationFailed
        }
    }
}
