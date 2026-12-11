import Foundation

enum MacPrivateReceiverServiceDelivery: Sendable {
    case connection(MacPrivateReceiverConnectionEvent)
    case admittedFrame(MacPrivateReceiverAdmittedFrame)
    case postReadyControl(MacPrivateReceiverPostReadyControl)
    case keyframeRequestCompleted(
        MacPrivateSessionControlWireContext,
        MacPrivateReceiverConnectionCommandResult
    )
    case inputResetCompleted(
        MacPrivateSessionControlWireContext,
        UInt64,
        MacPrivateReceiverConnectionCommandResult
    )
    case connectionStopped
}

/// All production callbacks originate on `MacReceiverTransportRuntime.ownerQueue`. Enqueuing them
/// directly onto the serial main queue preserves that order and avoids unordered detached tasks.
final class MacPrivateReceiverServiceCallbackBridge: @unchecked Sendable {
    typealias Enqueue = @Sendable (
        @escaping @MainActor @Sendable () -> Void
    ) -> Void

    weak var service: MacPrivateReceiverService?
    let credentialRecoveryFence = MacPrivateReceiverCredentialRecoveryFence()
    private let enqueue: Enqueue

    init() {
        enqueue = { operation in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    operation()
                }
            }
        }
    }

    init(enqueue: @escaping Enqueue) {
        self.enqueue = enqueue
    }

    func connectionEvent(_ event: MacPrivateReceiverConnectionEvent) {
        if case .ownerOpened = event { credentialRecoveryFence.ownerOpened() }
        deliver(.connection(event))
    }

    func admittedFrame(_ frame: MacPrivateReceiverAdmittedFrame) {
        deliver(.admittedFrame(frame))
    }

    func postReadyControl(_ control: MacPrivateReceiverPostReadyControl) {
        deliver(.postReadyControl(control))
    }

    func connectionStopped() {
        deliver(.connectionStopped)
    }

    func keyframeRequestCompleted(
        context: MacPrivateSessionControlWireContext,
        result: MacPrivateReceiverConnectionCommandResult
    ) {
        deliver(.keyframeRequestCompleted(context, result))
    }

    func inputResetCompleted(
        context: MacPrivateSessionControlWireContext,
        remoteResetID: UInt64,
        result: MacPrivateReceiverConnectionCommandResult
    ) {
        deliver(.inputResetCompleted(context, remoteResetID, result))
    }

    private func deliver(_ value: MacPrivateReceiverServiceDelivery) {
        enqueue { [weak self] in
            self?.service?.receive(value)
        }
    }
}

/// Hops the platform approval effect to the existing main-actor UI without creating a window.
final class MacPrivateReceiverServiceApprovalBridge: @unchecked Sendable {
    weak var service: MacPrivateReceiverService?
    private let approval: MacPrivateReceiverServiceApproval

    init(approval: @escaping MacPrivateReceiverServiceApproval) {
        self.approval = approval
    }

    func request(
        _ request: MacPrivateResponderEnrollmentApprovalRequest,
        completion: @escaping (Result<Bool, MacPrivateResponderPlatformError>) -> Void
    ) {
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.service?.lifecycle == .running else {
                    completion(.failure(.init("receiver_service_not_running")))
                    return
                }
                self.service?.approvalRequested(request)
                self.approval(request) { [weak self] result in
                    self?.service?.approvalCompleted(request, result: result)
                    completion(result)
                }
            }
        }
    }
}
