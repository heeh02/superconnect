import Foundation
import OSLog
import SuperconnectCore

/// Small, privacy-safe receiver timeline for field repros. It records only lifecycle categories,
/// never peer identifiers, session/operation numbers, addresses or approval text.
enum MacPrivateReceiverDiagnosticLog {
    enum Event: String {
        case listenerStartRequested = "listener_start_requested"
        case listenerStopRequested = "listener_stop_requested"
        case listenerBinding = "listener_binding"
        case listenerListening = "listener_listening"
        case listenerRetryScheduled = "listener_retry_scheduled"
        case listenerEndpointUnavailable = "listener_endpoint_unavailable"
        case listenerRouteStopped = "listener_route_stopped"
        case listenerReady = "listener_ready"
        case listenerIssue = "listener_issue"
        case networkEndpointAvailable = "network_endpoint_available"
        case networkEndpointChanged = "network_endpoint_changed"
        case networkEndpointUnavailable = "network_endpoint_unavailable"
        case pendingClient = "pending_client"
        case clientReady = "client_ready"
        case pairingPrompt = "pairing_prompt"
        case ownerOpened = "owner_opened"
        case ownerActive = "owner_active"
        case capabilityCommitted = "capability_committed"
        case sessionReady = "session_ready"
        case approvalRequested = "approval_requested"
        case approvalApproved = "approval_approved"
        case approvalRejected = "approval_rejected"
        case approvalFailed = "approval_failed"
        case credentialRecoveryOffered = "credential_recovery_offered"
        case credentialRecoveryRemoved = "credential_recovery_removed"
        case credentialRecoveryFailed = "credential_recovery_failed"
        case ownerFailed = "owner_failed"
        case ownerReleased = "owner_released"
        case transportFatal = "transport_fatal"
        case handshakeTimerArmed = "handshake_timer_armed"
        case handshakeTimerFired = "handshake_timer_fired"
        case handshakeTimerCancelled = "handshake_timer_cancelled"
    }

    private static let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "com.superconnect",
        category: "receiver"
    )

    static func event(_ value: Event) {
        logger.info("receiver_event=\(value.rawValue, privacy: .public)")
    }

    static func phase(_ value: MacPrivateReceiverPresentationPhase) {
        let name: String
        switch value {
        case .idle: name = "idle"
        case .listening: name = "listening"
        case .authenticating: name = "authenticating"
        case .awaitingApproval: name = "awaiting_approval"
        case .preparingMedia: name = "preparing_media"
        case .awaitingAnchor: name = "awaiting_anchor"
        case .streaming: name = "streaming"
        case .recovering: name = "recovering"
        case .degraded: name = "degraded"
        case .failed: name = "failed"
        }
        logger.info("receiver_phase=\(name, privacy: .public)")
    }

    static func listenerStatus(_ status: PortableListenerStatus) {
        switch status {
        case .appStarted: break
        case .appStopped: event(.listenerRouteStopped)
        case .binding: event(.listenerBinding)
        case .listening: event(.listenerListening)
        case .retryScheduled: event(.listenerRetryScheduled)
        case .endpointUnavailable: event(.listenerEndpointUnavailable)
        case .routeStopped: event(.listenerRouteStopped)
        case .identifierSpaceExhausted: event(.listenerIssue)
        }
    }
}
