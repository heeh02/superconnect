import Foundation
import SuperconnectCore

/// Value-only production policy selected before the private responder is composed.
///
/// This type deliberately contains no product-tier decision. Its capability authorization is an
/// already-authorized input, while presentation remains an injected platform effect.
public struct MacPrivateReceiverDependencyConfiguration: Equatable, Sendable {
    public let handshakeTimeoutSeconds: UInt32
    public let capability: MacPrivateResponderCapabilityDriver.Configuration

    public init(
        handshakeTimeoutSeconds: UInt32 = 30,
        capability: MacPrivateResponderCapabilityDriver.Configuration
    ) {
        self.handshakeTimeoutSeconds = handshakeTimeoutSeconds
        self.capability = capability
    }
}

public enum MacPrivateReceiverDependencyFactoryError: Error, Equatable, Sendable {
    case invalidHandshakeTimeout
    case invalidCapability
}

/// Production dependency composition for one `MacPrivateReceiverConnectionRuntime`.
///
/// Every closure constructs a fresh owner-scoped driver. Credential persistence is intentionally
/// shared through the injected secure store, but queues, timer state, approval tickets, entropy and
/// capability reducer state never cross owner/session contexts.
public enum MacPrivateReceiverDependencyFactory {
    public static func make(
        configuration: MacPrivateReceiverDependencyConfiguration,
        pairSecretStore: any PairSecretStore,
        approval: @escaping MacPrivateResponderEnrollmentApprovalDriver.Approval
    ) throws -> MacPrivateReceiverConnectionDependencies {
        guard configuration.handshakeTimeoutSeconds > 0,
              configuration.handshakeTimeoutSeconds <= UInt32(Int32.max) else {
            throw MacPrivateReceiverDependencyFactoryError.invalidHandshakeTimeout
        }
        do {
            _ = try MacPrivateResponderCapabilityDriver(configuration: configuration.capability)
        } catch {
            throw MacPrivateReceiverDependencyFactoryError.invalidCapability
        }

        let timeout = DispatchTimeInterval.seconds(Int(configuration.handshakeTimeoutSeconds))
        let capability = configuration.capability

        return MacPrivateReceiverConnectionDependencies(
            makeTimer: { context in
                MacPrivateResponderHandshakeTimerDriver(context: context, timeout: timeout)
            },
            makeCredentialStore: { context in
                MacPrivateResponderPairSecretCredentialStore(
                    store: pairSecretStore,
                    scheduler: MacPrivateResponderSerialWorkScheduler(context: context)
                )
            },
            makeApproval: { context in
                MacPrivateResponderEnrollmentApprovalDriver(
                    context: context,
                    executor: DispatchQueue(
                        label: "superconnect.private.responder.approval.\(context.owner.rawValue).\(context.sessionGeneration.rawValue)",
                        qos: .userInitiated,
                        autoreleaseFrequency: .workItem
                    ),
                    approval: approval
                )
            },
            makeCryptography: { context in
                MacPrivateResponderAuthCryptography(
                    entropy: MacPrivateResponderSystemEntropy(),
                    scheduler: MacPrivateResponderSerialWorkScheduler(context: context)
                )
            },
            makeCapability: { _ in
                try MacPrivateResponderCapabilityDriver(configuration: capability)
            }
        )
    }
}
