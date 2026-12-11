import Combine
import Foundation
import SuperconnectCore

enum TunnelReopenResult {
    case ready(TunnelTarget)
    case unavailable(AppError)
}

/// Platform-neutral truth projected from the paid display-topology owner. The GUI never interprets
/// CoreGraphics stages; it only reconciles the user's requested value with this actual outcome.
enum PrimaryDisplayActivationState: Equatable, Sendable {
    case inactive
    case waitingForDisplay
    case active
    case busy
    case promotionFailed
    case restorationFailed
}

/// Exact proof that an engine completed a handshake for the immutable configuration captured when
/// that session generation opened. Generic connection state cannot safely release a topology handoff.
struct ProjectionSessionCommit: Equatable, Sendable {
    let requestRevision: UInt64
    let sessionGeneration: Int
    let intent: ProjectionIntent
    let displayGraphEpoch: UInt64

    init(
        requestRevision: UInt64,
        sessionGeneration: Int,
        intent: ProjectionIntent,
        displayGraphEpoch: UInt64 = 0
    ) {
        self.requestRevision = requestRevision
        self.sessionGeneration = sessionGeneration
        self.intent = intent
        self.displayGraphEpoch = displayGraphEpoch
    }
}

enum ProjectionCommitValidation: Equatable, Sendable {
    case current
    case stale
}

enum ConnectionDisconnectOutcome: Equatable, Sendable {
    case complete
    case restorePending
}

/// What one outbound source link does inside `ConnectionCoordinator`'s per-device registry.
/// `HostConnection` is the sole production implementation; injected test/compatibility engines keep
/// the coordinator independently testable. The private inbound receiver is a listener-scoped global
/// service in `SuperconnectPrivateReverseSink`, not a second engine in this outbound registry.
/// Telemetry remains optional and quarantined to engines that produce it.
protocol ConnectionEngine: AnyObject {
    var statePublisher: AnyPublisher<ConnectionState, Never> { get }
    var telemetryPublisher: AnyPublisher<SessionTelemetry, Never>? { get }
    var primaryDisplayPublisher: AnyPublisher<PrimaryDisplayActivationState, Never>? { get }
    var projectionSessionPublisher: AnyPublisher<ProjectionSessionCommit, Never>? { get }
    var displayGraphMutationPublisher: AnyPublisher<DisplayGraphMutationRequest, Never>? { get }
    var displayGraphParticipantID: UUID? { get }
    var hasPendingDisplayGraphMutation: Bool { get }
    var hasRetainedPrimaryTopology: Bool { get }
    var hasPendingPrimaryDisplayRestore: Bool { get }
    func start(over target: TunnelTarget)
    /// Start the complete discovery/path/dial/session lifecycle through the universal Rust recovery
    /// reducer. Returns false for compatibility engines that need the coordinator's legacy open path.
    func startRecovering(with source: ConnectionRecoverySource) -> Bool
    func disconnect()
    func disconnectAsync(completion: @escaping (ConnectionDisconnectOutcome) -> Void)
    /// Adjust the encode bitrate (Mbps) of a live link. Host-only; see the default below.
    func setBitrate(_ mbps: Int)
    /// Provide a wireless proximity-pairing token to present in the handshake (nil = none). Host-only.
    func setPairingToken(_ token: String?)
    /// For WIRELESS/LAN targets: dial over the physical interface, excluding virtual (VPN/utun) ones,
    /// so a VPN like EasyConnect can't hijack the LAN route. Off for wired (loopback). Host-only.
    func setAvoidVirtualInterfaces(_ avoid: Bool)
    /// Supporter low-latency (open-core, private): preference to route VIDEO over UDP. Read at
    /// pipeline build; actually used only on a WIRELESS link where the peer advertised a UDP port. Host-only.
    func setLowLatencyEnabled(_ on: Bool)
    /// Supply the already-authorized session intent before the tunnel starts. Engines never inspect
    /// account tiers or prices; they only materialize this typed topology/transport decision.
    func setProjectionIntent(_ intent: ProjectionIntent)
    @discardableResult func requestProjectionIntent(_ intent: ProjectionIntent) -> UInt64
    /// Issues a fresh immutable session revision even when the value is unchanged. Display-graph
    /// mutations use this after the queue drains so PRIMARY is never re-applied from a commit that
    /// predates the virtual-display topology it is about to promote.
    @discardableResult
    func refreshProjectionIntent(_ intent: ProjectionIntent) -> UInt64
    /// Revalidates a queued commit on the engine lifecycle queue. Coordinator revision/intent
    /// matching alone cannot distinguish a delayed commit from an older session generation.
    func validateProjectionCommit(
        _ commit: ProjectionSessionCommit,
        completion: @escaping (ProjectionCommitValidation) -> Void
    )
    /// Re-establish the underlying tunnel (re-run the USB port-forward) and yield a FRESH dial target
    /// before each reconnect attempt — so a WIRED link self-heals when the forward was cleared (USB
    /// hiccup / adb-server restart): the old retry reconnected the socket to a now-dead local port and
    /// looped on "Connection refused" forever. `.unavailable` forbids dialing the previous target;
    /// wireless reopen returns `.ready` with the same host:port. Host-only.
    func setTunnelReopen(_ reopen: (() async -> TunnelReopenResult)?)
    /// Force a reconnect on system WAKE. Across sleep the SCStream dies and the CGVirtualDisplay is
    /// invalidated without raising any TCP/producer error, so the passive heartbeat is slow (or, on a
    /// half-open socket, never) to notice. The coordinator fans this out to every live link on
    /// NSWorkspace.didWake; the engine rebuilds a FRESH display + capture. No-op when not live.
    func wakeReconnect()
    /// Paid "headless / tablet-as-primary-screen": promote this connection's virtual display to the Mac's
    /// MAIN display (menu bar + full desktop) so a monitor-less Mac (e.g. a Mac mini) uses the tablet as
    /// its one screen. Applied at pipeline build and live; restored on teardown. Host-only.
    func setPrimaryDisplay(_ on: Bool)
    /// The final mutation command is fenced again inside the engine's lifecycle queue. A commit can
    /// become stale while Combine delivers it to the coordinator, so matching only in UI state is unsafe.
    func setPrimaryDisplay(_ on: Bool, requiring commit: ProjectionSessionCommit?)
}

extension ConnectionEngine {
    var primaryDisplayPublisher: AnyPublisher<PrimaryDisplayActivationState, Never>? { nil }
    var projectionSessionPublisher: AnyPublisher<ProjectionSessionCommit, Never>? { nil }
    var displayGraphMutationPublisher: AnyPublisher<DisplayGraphMutationRequest, Never>? { nil }
    var displayGraphParticipantID: UUID? { nil }
    var hasPendingDisplayGraphMutation: Bool { false }
    var hasRetainedPrimaryTopology: Bool { false }
    var hasPendingPrimaryDisplayRestore: Bool { false }
    func startRecovering(with source: ConnectionRecoverySource) -> Bool { false }
    func disconnectAsync(completion: @escaping (ConnectionDisconnectOutcome) -> Void) {
        disconnect()
        completion(hasPendingPrimaryDisplayRestore ? .restorePending : .complete)
    }
    /// Default: ignore for injected compatibility/test engines; `HostConnection` overrides it.
    func setBitrate(_ mbps: Int) {}
    /// Default: ignore — only the host presents a pairing token in its `hello`.
    func setPairingToken(_ token: String?) {}
    /// Default: ignore — only the host dials out (and so cares about interface selection).
    func setAvoidVirtualInterfaces(_ avoid: Bool) {}
    /// Default: ignore — only the host encodes/sends VIDEO, so only it cares about the UDP path.
    func setLowLatencyEnabled(_ on: Bool) {}
    /// Default: ignore — legacy/test engines need not understand projection topology.
    func setProjectionIntent(_ intent: ProjectionIntent) {}
    @discardableResult
    func requestProjectionIntent(_ intent: ProjectionIntent) -> UInt64 {
        setProjectionIntent(intent)
        return 0
    }
    @discardableResult
    func refreshProjectionIntent(_ intent: ProjectionIntent) -> UInt64 {
        requestProjectionIntent(intent)
    }
    func validateProjectionCommit(
        _ commit: ProjectionSessionCommit,
        completion: @escaping (ProjectionCommitValidation) -> Void
    ) {
        _ = commit
        completion(.stale)
    }
    /// Default: ignore — only the host dials out, so only it needs to re-establish a wired tunnel.
    func setTunnelReopen(_ reopen: (() async -> TunnelReopenResult)?) {}
    /// Default: ignore — compatibility/test engines may have nothing to rebuild on wake.
    func wakeReconnect() {}
    /// Default: ignore — only a host engine owns a virtual display to promote to main.
    func setPrimaryDisplay(_ on: Bool) {}
    func setPrimaryDisplay(_ on: Bool, requiring commit: ProjectionSessionCommit?) {
        setPrimaryDisplay(on)
    }
}
