#if SC_MAC_PRIVATE_RECEIVER
import AppKit
import Combine
import SuperconnectBaselineEntitlement
import SuperconnectCore
import SuperconnectPrivateReverseSink

struct MacPrivateReceiverApprovalPresentation: Identifiable, Equatable {
    let serviceLifetimeID: UInt64
    let ownerID: UInt64
    let sessionGeneration: UInt64
    let operationID: UInt64
    let peerName: String

    var id: String {
        "\(serviceLifetimeID):\(ownerID):\(sessionGeneration):\(operationID)"
    }
}

struct MacPrivateReceiverCredentialRecoveryPresentation: Identifiable, Equatable {
    let serviceLifetimeID: UInt64
    let offerID: String
    let deviceLabel: String
    let peerFingerprint: String
    let removalFailed: Bool

    var id: String { "\(serviceLifetimeID):\(offerID)" }
}

/// Typed role facts admitted by the Standard all-device composition before any receiver exists.
/// Commercial policy decides whether this pre-constructed service may start at runtime.
struct MacPrivateReceiverProductAuthorization: Equatable {
    let capabilities: PortableCapabilityAuthorization

    private init(capabilities: PortableCapabilityAuthorization) {
        self.capabilities = capabilities
    }

    private static let standardAllDevice = Self(capabilities: [
        .mediaReceiver,
        .mediaHost,
        .projectionExtend,
        .projectionMirror,
        .transportTCP,
    ])

    /// The current listener cannot bind a generic TCP source to the platform asserted by a signed
    /// v2 direction. Create receiver capability only for the retained v1/internal all-device path;
    /// v2 stays closed until a trustworthy native source-platform fact reaches this boundary.
    static func verifiedRuntimeGrant(_ entitlements: Entitlements) -> Self? {
        guard entitlements.receiverRoleAuthorized,
              entitlements.effectiveDirectionCapabilities == nil else { return nil }
        return .standardAllDevice
    }
}

@MainActor
protocol MacPrivateReceiverServiceDriving: AnyObject {
    var lifecycle: MacPrivateReceiverServiceLifecycle { get }
    var presentation: MacPrivateReceiverDashboardPresentation { get }
    var negotiatedInputPolicy: CollaborationInputPolicy? { get }
    var inputOwnershipState: PortableInputOwnershipState { get }
    var credentialRecovery: MacPrivateReceiverCredentialRecoveryOffer? { get }
    var videoView: ReceiverVideoView { get }

    @discardableResult
    func start() -> MacPrivateReceiverServiceCommandResult

    @discardableResult
    func stop(
        completion: (@MainActor () -> Void)?
    ) -> MacPrivateReceiverServiceCommandResult

    func stopDisplayedPeer()

    func takeApplicationShutdownWork() -> MacPrivateReceiverApplicationShutdownWork?

    func sendInput(
        _ event: InputEvent,
        completion: ((MacPrivateReceiverConnectionCommandResult) -> Void)?
    )

    func sendInputReset(
        reason: String,
        completion: ((MacPrivateReceiverConnectionCommandResult) -> Void)?
    )

    @discardableResult
    func beginInteractiveInput() -> Bool
    func endInteractiveInput(reason: String)

    @discardableResult
    func forgetCredential(offerID: String) -> MacPrivateReceiverCredentialForgetResult

}

extension MacPrivateReceiverService: MacPrivateReceiverServiceDriving {}

extension MacPrivateReceiverServiceDriving {
    var negotiatedInputPolicy: CollaborationInputPolicy? { nil }
    var inputOwnershipState: PortableInputOwnershipState { .local }
    var credentialRecovery: MacPrivateReceiverCredentialRecoveryOffer? { nil }

    func stopDisplayedPeer() {}

    func sendInput(
        _ event: InputEvent,
        completion: ((MacPrivateReceiverConnectionCommandResult) -> Void)?
    ) {
        completion?(.failedClosed)
    }

    func sendInputReset(
        reason _: String,
        completion: ((MacPrivateReceiverConnectionCommandResult) -> Void)?
    ) {
        completion?(.failedClosed)
    }

    func beginInteractiveInput() -> Bool { false }
    func endInteractiveInput(reason _: String) {}
    func forgetCredential(offerID _: String) -> MacPrivateReceiverCredentialForgetResult { .stale }
}

/// Existing-window adapter for the private receiver service. Its observable surface contains only
/// value presentation, approval and lifecycle facts; sockets, sessions and decoder owners stay below.
@MainActor
final class MacPrivateReceiverViewModel: ObservableObject {
    @Published private(set) var lifecycle: MacPrivateReceiverServiceLifecycle = .idle
    @Published private(set) var presentation = MacPrivateReceiverDashboardPresentation.detached()
    @Published private(set) var negotiatedInputPolicy: CollaborationInputPolicy?
    @Published private(set) var inputOwnershipState: PortableInputOwnershipState = .local
    @Published private(set) var approval: MacPrivateReceiverApprovalPresentation?
    @Published private(set) var credentialRecovery:
        MacPrivateReceiverCredentialRecoveryPresentation?
    /// Local service-lifetime fence. A rebuilt composition may legitimately restart its first
    /// Session generation at the same value; UI fences must distinguish those lifetimes.
    @Published private(set) var serviceLifetimeID: UInt64 = 0

    let videoView: ReceiverVideoView

    private struct PendingApproval {
        let id: String
        let completion: MacPrivateReceiverServiceApprovalCompletion
    }

    private var service: (any MacPrivateReceiverServiceDriving)?
    private var pendingApproval: PendingApproval?
    private var stopRequested = false

    init() {
        videoView = ReceiverVideoView(frame: .zero)
    }

    init(videoView: ReceiverVideoView) {
        self.videoView = videoView
    }

    @discardableResult
    func attach(_ service: any MacPrivateReceiverServiceDriving) -> Bool {
        guard service.videoView === videoView else { return false }
        if let current = self.service {
            // A receiver service owns one terminal lifetime. After a grant loss the composition
            // root may replace only a fully stopped service; an active service can never be hidden
            // or swapped underneath a live listener.
            guard current.lifecycle == .stopped else { return false }
            self.service = nil
            lifecycle = .idle
            presentation = .detached()
            approval = nil
            credentialRecovery = nil
        }
        self.service = service
        serviceLifetimeID = serviceLifetimeID == UInt64.max ? 1 : serviceLifetimeID + 1
        stopRequested = false
        lifecycle = service.lifecycle
        presentation = service.presentation
        negotiatedInputPolicy = service.negotiatedInputPolicy
        inputOwnershipState = service.inputOwnershipState
        syncCredentialRecovery()
        return true
    }

    func markUnavailable(_ detail: String) {
        guard service == nil || service?.lifecycle == .stopped else { return }
        presentation = .unavailable(detail: detail)
        credentialRecovery = nil
    }

    func start() {
        guard !stopRequested, let service else { return }
        _ = service.start()
        receiveLifecycle(service.lifecycle)
        syncCredentialRecovery()
    }

    func stop() {
        guard !stopRequested else { return }
        stopRequested = true
        failPendingApproval(code: "receiver_service_stopped")
        guard let service else {
            receiveLifecycle(.stopped)
            return
        }
        _ = service.stop { [weak self, weak service] in
            self?.receiveLifecycle(service?.lifecycle ?? .stopped)
            self?.syncCredentialRecovery()
        }
        receiveLifecycle(service.lifecycle)
        syncCredentialRecovery()
    }

    func stopDisplayedPeer() {
        service?.stopDisplayedPeer()
    }

    func takeApplicationShutdownWork() -> MacPrivateReceiverApplicationShutdownWork? {
        guard !stopRequested else { return nil }
        stopRequested = true
        failPendingApproval(code: "receiver_service_stopped")
        guard let service else {
            receiveLifecycle(.stopped)
            return nil
        }
        let work = service.takeApplicationShutdownWork()
        receiveLifecycle(service.lifecycle)
        syncCredentialRecovery()
        return work
    }

    func sendInput(
        _ event: InputEvent,
        completion: ((MacPrivateReceiverConnectionCommandResult) -> Void)? = nil
    ) {
        service?.sendInput(event, completion: completion)
    }

    func sendInputReset(
        reason: String,
        completion: ((MacPrivateReceiverConnectionCommandResult) -> Void)? = nil
    ) {
        service?.sendInputReset(reason: reason, completion: completion)
    }

    @discardableResult
    func beginInteractiveInput() -> Bool {
        let result = service?.beginInteractiveInput() ?? false
        inputOwnershipState = service?.inputOwnershipState ?? .local
        return result
    }

    func endInteractiveInput(reason: String) {
        service?.endInteractiveInput(reason: reason)
        inputOwnershipState = service?.inputOwnershipState ?? .local
    }

    @discardableResult
    func forgetCredential(
        presentationID: String
    ) -> MacPrivateReceiverCredentialForgetResult {
        guard let credentialRecovery,
              credentialRecovery.id == presentationID,
              let service else { return .stale }
        let result = service.forgetCredential(offerID: credentialRecovery.offerID)
        syncCredentialRecovery()
        return result
    }

    func receive(_ event: MacPrivateReceiverServiceEvent) {
        switch event {
        case .lifecycleChanged(let value): receiveLifecycle(value)
        case .connection: break
        default: break
        }
        syncCredentialRecovery()
    }

    func receivePresentation(_ value: MacPrivateReceiverDashboardPresentation) {
        guard lifecycle != .stopped else { return }
        presentation = value
        negotiatedInputPolicy = service?.negotiatedInputPolicy
        inputOwnershipState = service?.inputOwnershipState ?? .local
        syncCredentialRecovery()
    }

    func requestApproval(
        _ request: MacPrivateResponderEnrollmentApprovalRequest,
        completion: @escaping MacPrivateReceiverServiceApprovalCompletion
    ) {
        guard lifecycle == .running, !stopRequested else {
            completion(.failure(.init("receiver_service_not_running")))
            return
        }
        guard pendingApproval == nil else {
            completion(.failure(.init("receiver_approval_busy")))
            return
        }
        let value = MacPrivateReceiverApprovalPresentation(
            serviceLifetimeID: serviceLifetimeID,
            ownerID: request.ownerContext.owner.rawValue,
            sessionGeneration: request.operationContext.generation.rawValue,
            operationID: request.operationContext.operation.rawValue,
            peerName: request.peer.rawValue
        )
        pendingApproval = .init(id: value.id, completion: completion)
        approval = value
    }

    func resolveApproval(approvalID: String, approved: Bool) {
        guard let pendingApproval, pendingApproval.id == approvalID else { return }
        self.pendingApproval = nil
        approval = nil
        pendingApproval.completion(.success(approved))
    }

    /// Compatibility seam for non-UI tests and existing owner-local callers. Production UI actions
    /// must pass the captured approval ID so a late alert cannot resolve a newer owner/session.
    func resolveApproval(approved: Bool) {
        guard let approval else { return }
        resolveApproval(approvalID: approval.id, approved: approved)
    }

    func cancelApproval() {
        resolveApproval(approved: false)
    }

    var isConnectionActive: Bool {
        switch presentation.snapshot.phase {
        case .authenticating, .awaitingApproval, .preparingMedia, .awaitingAnchor,
             .streaming, .recovering, .degraded:
            true
        case .idle, .listening, .failed:
            false
        }
    }

    private func receiveLifecycle(_ value: MacPrivateReceiverServiceLifecycle) {
        guard lifecycle != .stopped else { return }
        lifecycle = value
        if value == .stopping || value == .stopped {
            failPendingApproval(code: "receiver_service_stopped")
        }
    }

    private func syncCredentialRecovery() {
        credentialRecovery = service?.credentialRecovery.map { offer in
            MacPrivateReceiverCredentialRecoveryPresentation(
                serviceLifetimeID: serviceLifetimeID,
                offerID: offer.id,
                deviceLabel: offer.deviceLabel,
                peerFingerprint: offer.peerFingerprint,
                removalFailed: offer.removalFailed
            )
        }
    }

    private func failPendingApproval(code: String) {
        guard let pendingApproval else { return }
        self.pendingApproval = nil
        approval = nil
        pendingApproval.completion(.failure(.init(code)))
    }
}
#endif
