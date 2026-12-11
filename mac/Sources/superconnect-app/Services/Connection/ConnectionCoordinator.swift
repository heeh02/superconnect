import Foundation
import Combine
import SuperconnectCore

/// Native-owned facts supplied when constructing the per-device connection engine. The endpoint is
/// retained as an input because a generic authenticated peer self-report cannot establish an OS.
struct ConnectionEngineContext: Equatable, Sendable {
    let role: Role
    let endpoint: Endpoint
}

/// Selects the outbound source engine for a role and native endpoint. Production supplies
/// `HostConnection`; tests may ignore the context. The private inbound receiver is listener-scoped
/// application service state and deliberately does not enter this per-device outbound registry.
typealias RoleFactory = (ConnectionEngineContext) -> ConnectionEngine
/// Selects the tunnel by ENDPOINT, not badge kind — so multiple wired bridges coexist:
/// `.wiredHdc`→HdcFportTunnel (HarmonyOS), `.wiredAdb`→AdbFportTunnel (Android), `.tcp`→DirectTunnel.
/// Adding a brand-specific bridge later is a new Endpoint case + TunnelService impl — nothing here changes.
typealias TunnelFactory = (Endpoint) -> TunnelService

/// Owns the connect/disconnect/teardown lifecycle for EVERY connected device — a `deviceID`-keyed
/// registry, so multiple tablets can be live extended displays at once (#51 Layer A). Each entry is
/// an independent `(engine, tunnel)` pair with its own state + telemetry; connecting or disconnecting
/// one device never touches the others. Role- and transport-agnostic via the injected factories
/// (unit-testable with fakes). The wire is unchanged — the protocol is already transport-per-session.
///
/// Registry key = `Device.id` (the hdc serial today: the discovery/teardown/dedup key). The
/// v2-handshake `peerId` is the future cross-transport trust identity (`ARCHITECTURE.md` §5/§6) but
/// is only known after the handshake, so it can't key the registry at connect time.
final class ConnectionCoordinator: ObservableObject {
    @Published private(set) var states: [String: ConnectionState] = [:]
    @Published private(set) var telemetry: [String: SessionTelemetry] = [:]
    /// Per-device paid primary-display outcome. Values come from the engine's platform owner; the
    /// coordinator only preserves device identity and never re-interprets the transaction.
    @Published var primaryDisplayStates: [String: PrimaryDisplayActivationState] = [:]

    private let tunnelFor: TunnelFactory
    private let engineFor: RoleFactory
    /// The injected cross-device conflict policy (single-active-per-physical-tablet). The coordinator
    /// asks and obeys; it never owns the predicate (keeps this registry a dumb, per-device-isolated
    /// store). See docs/CONFLICTS.md.
    private let policy: ConnectionPolicy
    private let retryClock: RetryClock
    /// Optional: maps a (possibly stale) device snapshot to the freshest endpoint discovery currently
    /// knows. A wireless tablet's IP can change under a live connection (DHCP / roam / Mac-side
    /// network switch); reconnects consult this so they dial the NEW address instead of looping on
    /// the connect-time snapshot until the connect-timeout cap gives up. nil ⇒ snapshot is final.
    /// `async` because the backing DeviceStore is @MainActor — the engine calls this off a
    /// background Task, and the hop is what closes the Stage-0a Dictionary data race.
    private let endpointRefresher: ((Device) async -> Endpoint?)?

    /// One live link per device: the engine, its tunnel, and the subscriptions feeding `states`/`telemetry`.
    final class ManagedConnection {
        let device: Device
        let engine: ConnectionEngine
        let tunnel: TunnelService
        var projectionIntent: ProjectionIntent
        var projectionRequestRevision: UInt64
        var lastProjectionSessionCommit: ProjectionSessionCommit?
        var pendingDisplayGraphMutation: DisplayGraphMutationRequest?
        var shutdownWaiter: DispatchSemaphore?
        var bag = Set<AnyCancellable>()
        /// The peer's cross-transport identity, learned from hello_ack telemetry (nil until confirmed).
        /// Used for Tier-2 reconciliation of the wired+wireless duplicate the connect-time policy can't
        /// pre-detect.
        var peerID: String?
        /// Monotonic connect order — the single-active sweep keeps the EARLIEST link per peer.
        let startSeq: Int
        /// Latches the "streaming with empty peerId" diagnostic so it logs ONCE per link, not ~1/sec.
        var warnedNoPeerID = false
        /// Guards the asynchronous initial tunnel open and its retry delay against disconnect.
        var openGeneration = 0
        var openTask: Task<Void, Never>?
        /// Until the tunnel succeeds, the coordinator owns `.connecting`/`.waitingForDevice`.
        var engineStarted = false
        init(
            device: Device,
            engine: ConnectionEngine,
            tunnel: TunnelService,
            projectionIntent: ProjectionIntent,
            projectionRequestRevision: UInt64,
            startSeq: Int
        ) {
            self.device = device
            self.engine = engine
            self.tunnel = tunnel
            self.projectionIntent = projectionIntent
            self.projectionRequestRevision = projectionRequestRevision
            self.startSeq = startSeq
        }
    }
    var conns: [String: ManagedConnection] = [:]
    /// A manually disconnected engine stays alive only when its platform owner still has a restore
    /// token. It is absent from live-device/UI state but remains callable for an explicit OFF retry.
    var pendingPrimaryRestores: [String: ManagedConnection] = [:]
    var disconnectingConnections: [String: ManagedConnection] = [:]
    var shutdownRetainedConnections: [String: ManagedConnection] = [:]
    var primaryDisplayTargetID: String?
    var requestedPrimaryDisplayTargetID: String?
    var requestedPrimaryDisplayIntent: ProjectionIntent?
    enum PrimaryDisplayTransition: Equatable {
        case restoringOld(String)
        case restoringForGraph(String, String)
        case renegotiatingOld(String, UInt64, ProjectionIntent)
        case negotiatingTarget(String, UInt64, ProjectionIntent)
        case awaitingTargetDisplay(String, ProjectionSessionCommit)
    }
    var primaryDisplayTransition: PrimaryDisplayTransition?
    var primaryDisplayGraphRequesterID: String?
    private var connectSeq = 0

    init(
        tunnelFor: @escaping TunnelFactory,
        engineFor: @escaping RoleFactory,
        policy: ConnectionPolicy,
        retryClock: RetryClock = SystemRetryClock(),
        endpointRefresher: ((Device) async -> Endpoint?)? = nil
    ) {
        self.tunnelFor = tunnelFor
        self.engineFor = engineFor
        self.policy = policy
        self.retryClock = retryClock
        self.endpointRefresher = endpointRefresher
    }

    // MARK: - Queries

    /// Device ids with a live (connecting or connected) link.
    var connectedDeviceIDs: [String] { Array(conns.keys) }
    /// Immutable discovery snapshot retained by each managed connection. Discovery is eventually
    /// consistent; these keep live cards visible while HDC/mDNS/BLE briefly disappears.
    var managedDeviceSnapshots: [Device] { conns.values.map(\.device) }
    /// Number of live links — drives the advisory soft cap in the UI.
    var activeCount: Int { conns.count }
    func state(for id: String) -> ConnectionState { states[id] ?? .idle }
    func clearPublishedConnectionState(for id: String) {
        states[id] = nil
        telemetry[id] = nil
    }

    // MARK: - Lifecycle (per device)

    /// Bring up a link for `device`. Idempotent (ignored if already live) and independent of every
    /// other connection — no longer tears anything else down.
    func connect(
        _ device: Device,
        as role: Role = .host,
        intent: ProjectionIntent = ProjectionIntent()
    ) {
        guard conns[device.id] == nil, pendingPrimaryRestores[device.id] == nil,
              disconnectingConnections[device.id] == nil else { return }
        var boundIntent = intent
        if requestedPrimaryDisplayTargetID == device.id,
           let requestedPrimaryDisplayIntent {
            boundIntent = requestedPrimaryDisplayIntent
        } else if boundIntent.mode == .primary {
            // A primary-capable intent is still identity-scoped. Without an exact registered target,
            // fail closed to extension rather than letting a second peer negotiate the paid topology.
            boundIntent.mode = .extend
        }
        diag("connect id=\(device.id) transport=\(device.transport) endpoint=\(device.endpoint)")

        // Cross-device conflict gate: refuse a connection to a physical tablet that already has a live
        // link (e.g. the same tablet shown as a second wireless card). SOFT — it only blocks a provable
        // same-device duplicate; distinct tablets always pass, so one Mac → many tablets is unaffected.
        if case .refuse(let reason) = policy.admit(device, against: liveLinkInfos()) {
            diag("admit REFUSED id=\(device.id) (\(reason)) — already connected to this tablet")
            states[device.id] = .blocked(reason)
            return
        }

        if let err = SystemPermissions.preflight(for: role, intent: boundIntent) {
            states[device.id] = .needsPermission(err)
            return
        }

        let tunnel = tunnelFor(device.endpoint)
        let engine = engineFor(.init(role: role, endpoint: device.endpoint))
        let projectionRequestRevision = engine.requestProjectionIntent(boundIntent)
        engine.setPairingToken(device.pairingToken)   // wireless BLE proximity token (nil otherwise)
        // Wireless targets dial over the physical NIC (exclude VPN/utun) so a VPN can't hijack the LAN
        // route; wired (hdc/loopback) keeps default routing.
        engine.setAvoidVirtualInterfaces(device.transport == .wireless)
        // Wired bridge identifiers are stable and can be reopened directly. A wireless endpoint is
        // valid only when the current discovery generation returns it: nil is WAIT, never permission
        // to fall back to the connect-time IP. This is the central stale-address invariant.
        let endpoint = device.endpoint
        let refresher = endpointRefresher
        let resolveFreshEndpoint: () async -> Endpoint? = {
            if device.transport == .wireless { return await refresher?(device) }
            return endpoint
        }
        engine.setTunnelReopen {
            tunnel.close()
            guard let target = await resolveFreshEndpoint() else {
                return .unavailable(.tunnelFailed)
            }
            do {
                return .ready(try await tunnel.open(for: target))
            } catch {
                return .unavailable((error as? AppError) ?? .tunnelFailed)
            }
        }
        let recoverySource = ConnectionRecoverySource(
            isWireless: device.transport == .wireless,
            refreshEndpoint: resolveFreshEndpoint,
            openEndpoint: { fresh in
                tunnel.close()
                do { return .ready(try await tunnel.open(for: fresh)) }
                catch { return .unavailable((error as? AppError) ?? .tunnelFailed) }
            }
        )
        connectSeq += 1
        let mc = ManagedConnection(
            device: device,
            engine: engine,
            tunnel: tunnel,
            projectionIntent: boundIntent,
            projectionRequestRevision: projectionRequestRevision,
            startSeq: connectSeq
        )
        conns[device.id] = mc
        states[device.id] = .connecting

        engine.statePublisher
            .receive(on: RunLoop.main)
            .sink { [weak self, weak mc] state in
                guard let self, let mc, mc.engineStarted,
                      self.conns[device.id] === mc else { return }
                self.states[device.id] = state
            }
            .store(in: &mc.bag)
        engine.projectionSessionPublisher?
            .receive(on: RunLoop.main)
            .sink { [weak self, weak mc] commit in
                guard let self, let mc, self.conns[device.id] === mc else { return }
                mc.lastProjectionSessionCommit = commit
                self.handleProjectionSessionCommit(commit, deviceID: device.id, connection: mc)
            }
            .store(in: &mc.bag)
        engine.displayGraphMutationPublisher?
            .receive(on: RunLoop.main)
            .sink { [weak self, weak mc] request in
                guard let self, let mc,
                      self.conns[device.id] === mc
                        || self.disconnectingConnections[device.id] === mc
                        || self.pendingPrimaryRestores[device.id] === mc
                        || self.shutdownRetainedConnections[device.id] === mc else { return }
                self.handleDisplayGraphMutationRequest(
                    request, deviceID: device.id, connection: mc
                )
            }
            .store(in: &mc.bag)
        engine.telemetryPublisher?
            .receive(on: RunLoop.main)
            .sink { [weak self, weak mc] t in
                guard let self, let mc, self.conns[device.id] === mc else { return }
                self.telemetry[device.id] = t
                // Tier-2: capture the peer's confirmed cross-transport identity (from hello_ack). Once
                // known, run the single-active sweep so the same physical tablet can't stay connected
                // over two transports. weak mc so the subscription in mc.bag doesn't retain-cycle the link.
                if let pid = t.peerId, !pid.isEmpty, mc.peerID != pid {
                    mc.peerID = pid
                    self.diag("peerId for id=\(device.id) = \(pid)")
                    self.enforceSingleActivePerPeer()
                } else if mc.peerID == nil, !mc.warnedNoPeerID,
                          (t.peerId ?? "").isEmpty, t.resolution != "—" {
                    // Streaming but NO peerId arrived — log it ONCE (not every telemetry tick): this is
                    // exactly the case that would defeat peer-based dedup (a tablet build not sending peerId).
                    mc.warnedNoPeerID = true
                    self.diag("WARN id=\(device.id) streaming with EMPTY peerId — dedup can't match")
                }
            }
            .store(in: &mc.bag)
        engine.primaryDisplayPublisher?
            .receive(on: RunLoop.main)
            .sink { [weak self, weak mc] state in
                guard let self, let mc,
                      self.conns[device.id] === mc
                        || self.pendingPrimaryRestores[device.id] === mc
                        || self.disconnectingConnections[device.id] === mc
                        || self.shutdownRetainedConnections[device.id] === mc else { return }
                self.handlePrimaryDisplayState(state, deviceID: device.id, connection: mc)
                if state == .inactive, self.pendingPrimaryRestores[device.id] === mc {
                    self.resumePendingDisconnect(mc, deviceID: device.id)
                }
            }
            .store(in: &mc.bag)

        if engine.startRecovering(with: recoverySource) {
            mc.engineStarted = true
        } else {
            mc.openGeneration &+= 1
            beginTunnelOpen(mc, generation: mc.openGeneration, attempt: 0)
        }
    }

    private func beginTunnelOpen(_ mc: ManagedConnection, generation: Int, attempt: Int) {
        let deviceID = mc.device.id
        let device = mc.device
        let tunnel = mc.tunnel
        let refresher = endpointRefresher
        mc.openTask = Task { [weak self, weak mc] in
            do {
                // Discovery is eventually consistent and a wireless IP can change before the first
                // tunnel succeeds. Refresh on every attempt, not only after an already-established
                // engine retries; otherwise a network switch traps the initial connect on a stale IP.
                let endpoint: Endpoint?
                if device.transport == .wireless {
                    endpoint = await refresher?(device)
                } else {
                    endpoint = device.endpoint
                }
                guard let endpoint else { throw AppError.tunnelFailed }
                let target = try await tunnel.open(for: endpoint)
                guard !Task.isCancelled else {
                    tunnel.close()
                    return
                }
                await MainActor.run { [weak self, weak mc] in
                    guard let self, let mc,
                          self.conns[deviceID] === mc,
                          mc.openGeneration == generation else {
                        tunnel.close()
                        return
                    }
                    mc.openTask = nil
                    mc.engineStarted = true
                    self.states[deviceID] = .connecting
                    mc.engine.start(over: target)
                }
            } catch {
                guard !Task.isCancelled else { return }
                let appError = (error as? AppError) ?? .tunnelFailed
                await MainActor.run { [weak self, weak mc] in
                    guard let self, let mc,
                          self.conns[deviceID] === mc,
                          mc.openGeneration == generation else { return }
                    if appError == .tunnelFailed {
                        self.diag("tunnel unavailable id=\(deviceID); retry attempt=\(attempt)")
                        self.states[deviceID] = .waitingForDevice
                        self.scheduleTunnelRetry(mc, generation: generation, attempt: attempt)
                    } else {
                        self.diag("tunnel open terminal id=\(deviceID) error=\(appError)")
                        self.failInitialTunnelOpen(mc, error: appError)
                    }
                }
            }
        }
    }

    private func scheduleTunnelRetry(_ mc: ManagedConnection, generation: Int, attempt: Int) {
        let delay = TunnelRetrySchedule.delay(attempt: attempt)
        let deviceID = mc.device.id
        let clock = retryClock
        mc.openTask = Task { [weak self, weak mc] in
            await clock.sleep(for: delay)
            guard !Task.isCancelled else { return }
            await MainActor.run { [weak self, weak mc] in
                guard let self, let mc,
                      self.conns[deviceID] === mc,
                      mc.openGeneration == generation else { return }
                self.beginTunnelOpen(mc, generation: generation, attempt: attempt + 1)
            }
        }
    }

    private func failInitialTunnelOpen(_ mc: ManagedConnection, error: AppError) {
        let deviceID = mc.device.id
        mc.openTask?.cancel()
        mc.openTask = nil
        mc.bag.removeAll()
        mc.tunnel.close()
        conns[deviceID] = nil
        states[deviceID] = .failed(error)
        telemetry[deviceID] = nil
    }

    /// Read-only projection of the live links for `ConnectionPolicy` (no internals leak out).
    private func liveLinkInfos() -> [LiveLinkInfo] {
        conns.values.map { mc in
            LiveLinkInfo(deviceID: mc.device.id, transport: mc.device.transport,
                         physicalKey: PhysicalKey.from(mc.device), peerID: mc.peerID)
        }
    }

    /// Tier-2 single-active enforcement. Once links report their cross-transport `peerId` (from
    /// hello_ack), at most ONE live link may exist per physical tablet. Group live links by `peerID`,
    /// keep the EARLIEST (incumbent), and tear down every later duplicate with `.blocked`. A full sweep
    /// (not pairwise) so it converges no matter the order peerIds arrive. This is the authoritative
    /// dedup for the wired+wireless-same-tablet case the connect-time policy can't pre-detect across the
    /// serial/host namespace gap. Main-thread only. See docs/CONFLICTS.md.
    private func enforceSingleActivePerPeer() {
        var keep: [String: ManagedConnection] = [:]   // peerID → best (healthiest, then earliest) live link
        // Health rank: a fully-connected link must outrank a still-connecting / failed / blocked one, so
        // the sweep never tears down a HEALTHY newer link in favour of a stalled earlier "incumbent".
        // startSeq is only the tiebreaker among equally-healthy links (keep the earliest of those).
        func healthRank(_ mc: ManagedConnection) -> Int {
            switch states[mc.device.id] {
            case .connected:  return 0
            case .connecting: return 1
            default:          return 2   // .failed / .blocked / .needsPermission / .idle / nil
            }
        }
        let ordered = conns.values.sorted { a, b in
            let ra = healthRank(a), rb = healthRank(b)
            return ra != rb ? ra < rb : a.startSeq < b.startSeq
        }
        for mc in ordered {
            guard let pid = mc.peerID, !pid.isEmpty else { continue }
            if let held = keep[pid] {
                let dup = mc.device.id
                diag("dedupe: block id=\(dup) — same tablet (peer \(pid)) already held by id=\(held.device.id)")
                disconnect(deviceID: dup)                     // clears conns/states/telemetry for dup
                states[dup] = .blocked(.alreadyConnectedElsewhere)
            } else {
                keep[pid] = mc
            }
        }
    }

    /// Append a diagnostic line to /tmp/sc-mac-diag.log (shared with HostConnection/BLE/TCP). Self-bounding.
    private func diag(_ s: String) {
        let path = "/tmp/sc-mac-diag.log"
        if let attrs = try? FileManager.default.attributesOfItem(atPath: path),
           let size = attrs[.size] as? Int, size > 256 * 1024 {
            try? FileManager.default.removeItem(atPath: path)
        }
        if !FileManager.default.fileExists(atPath: path) { FileManager.default.createFile(atPath: path, contents: nil) }
        if let h = FileHandle(forWritingAtPath: path) {
            h.seekToEndOfFile()
            if let d = ("COORD: " + s + "\n").data(using: .utf8) { h.write(d) }
            try? h.close()
        }
    }

}
