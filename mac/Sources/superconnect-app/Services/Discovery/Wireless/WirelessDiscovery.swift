import Foundation
import Combine
import Network

/// WIRELESS auto-discovery over mDNS/Bonjour: browses for `_superconnect._tcp` services (advertised
/// by tablets in wireless mode) and publishes one `.wireless` `Device` per resolved peer. Connecting
/// reuses the EXISTING path unchanged (`DirectTunnel` → `TcpTransport` → `HostConnection`) — Bonjour
/// is resolved here to a concrete `host:port`, so nothing downstream needs to know about mDNS.
/// Manual IP entry (`ManualDiscovery`) remains the fallback on networks that block mDNS.
///
/// Requires `NSBonjourServices` (`_superconnect._tcp`) + `NSLocalNetworkUsageDescription` in
/// Info.plist; on macOS the first browse triggers the Local Network privacy prompt.
final class WirelessDiscovery: RefreshableDeviceDiscovery {
    let kind: TransportKind = .wireless

    private let subject = CurrentValueSubject<[Device], Never>([])
    private let queue = DispatchQueue(label: "sc.wireless.discovery")
    private var browser: NWBrowser?
    /// Resolved devices keyed by Bonjour service name (all access on `queue`).
    private var found: [String: Device] = [:]
    /// Last browse facts keyed by service name. Bonjour can keep the service name stable while its
    /// endpoint or pairing TXT changes; retaining this fact lets one changed result replace its
    /// resolved card instead of continuing to dial an old address/token.
    private struct BrowseRecord: Equatable {
        let endpoint: NWEndpoint
        let peerKey: String?
    }
    private var browseRecords: [String: BrowseRecord] = [:]
    /// Transient resolver connections, kept alive until they resolve (all access on `queue`).
    private var resolving: [String: NWConnection] = [:]
    /// Network-path watcher: a Wi-Fi/VPN/Ethernet switch invalidates Bonjour's cached results AND
    /// every resolved endpoint, but NWBrowser does not reliably re-announce that — leaving cards
    /// pinned to dead IPs (one root cause of "切网后连不上"). On a path change we restart the browse
    /// from scratch so every service is re-resolved against the new path.
    private var pathMonitor: NWPathMonitor?
    private var pathGenerations = WirelessPathGenerationTracker()
    private var restartWork: DispatchWorkItem?

    var devices: AnyPublisher<[Device], Never> { subject.eraseToAnyPublisher() }

    func start() {
        queue.async { [weak self] in
            guard let self, self.browser == nil else { return }
            self.startBrowser()
            guard self.pathMonitor == nil else { return }
            let monitor = NWPathMonitor()
            monitor.pathUpdateHandler = { [weak self] path in
                self?.queue.async { self?.handlePathUpdate(path) }
            }
            monitor.start(queue: queue)
            pathMonitor = monitor
        }
    }

    /// Normalize a peerId UUID to the 16-hex short key used for dedup (first 8 bytes, lowercase, no
    /// hyphens) — the SAME value the BLE payload carries as 8 raw bytes. nil for an empty/garbage TXT.
    static func shortKey(fromUUID uuid: String) -> String? {
        let hex = uuid.replacingOccurrences(of: "-", with: "").lowercased()
        guard hex.count >= 16, hex.allSatisfy({ $0.isHexDigit }) else { return nil }
        return String(hex.prefix(16))
    }

    func stop() {
        queue.async { [weak self] in
            guard let self else { return }
            self.restartWork?.cancel(); self.restartWork = nil
            self.pathMonitor?.cancel(); self.pathMonitor = nil
            self.pathGenerations.reset()
            self.browser?.cancel(); self.browser = nil
            self.resolving.values.forEach { $0.cancel() }
            self.resolving.removeAll()
            self.found.removeAll()
            self.browseRecords.removeAll()
            self.subject.send([])
        }
    }

    func refresh() {
        queue.async { [weak self] in
            guard let self, self.browser != nil else { return }
            self.restartWork?.cancel(); self.restartWork = nil
            self.restartBrowser()
        }
    }

    // MARK: - internals (all on `queue`)

    private func startBrowser() {
        // `bonjourWithTXTRecord` (not plain `.bonjour`) so each result carries the tablet's TXT in
        // `result.metadata` — that's where the stable `pid` (peerId) lives for cross-source dedup.
        let b = NWBrowser(for: .bonjourWithTXTRecord(type: "_superconnect._tcp", domain: nil), using: NWParameters.tcp)
        b.browseResultsChangedHandler = { [weak self] results, _ in
            self?.queue.async { self?.handle(results) }
        }
        b.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            if case .failed = state { self.queue.async { self.scheduleRestart() } }
        }
        b.start(queue: queue)
        browser = b
    }

    private func handlePathUpdate(_: NWPath) {
        // The first callback is the baseline. Every later callback is a new network-path fact even
        // when both old and new Wi-Fi use the same `en0` interface name.
        guard pathGenerations.observePathDelivery() else { return }
        scheduleRestart()
    }

    /// Debounced full restart: a network switch fires a burst of path updates; coalesce them, then
    /// drop every cached resolution and re-browse so endpoints are resolved against the new path.
    private func scheduleRestart() {
        restartWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.restartBrowser() }
        restartWork = work
        queue.asyncAfter(deadline: .now() + 0.75, execute: work)
    }

    private func restartBrowser() {
        guard browser != nil else { return }
        browser?.cancel(); browser = nil
        resolving.values.forEach { $0.cancel() }
        resolving.removeAll()
        found.removeAll()
        browseRecords.removeAll()
        publish()   // cards vanish briefly, then reappear with endpoints valid on the new path
        startBrowser()
    }

    private func handle(_ results: Set<NWBrowser.Result>) {
        var present = Set<String>()
        var changed = false
        for r in results {
            guard case let .service(name, _, _, _) = r.endpoint else { continue }
            present.insert(name)
            let record = BrowseRecord(endpoint: r.endpoint, peerKey: Self.peerKey(from: r))
            let previousRecord = browseRecords.updateValue(record, forKey: name)
            let changedRecord = Self.browseRecordChanged(
                previousEndpoint: previousRecord?.endpoint,
                currentEndpoint: record.endpoint,
                previousPeerKey: previousRecord?.peerKey,
                currentPeerKey: record.peerKey
            )
            if changedRecord {
                if found.removeValue(forKey: name) != nil { changed = true }
                resolving[name]?.cancel()
                resolving[name] = nil
            }
            if resolving[name] == nil && (found[name] == nil || changedRecord) {
                resolve(record.endpoint, name: name, peerKey: record.peerKey)
            }
        }
        // Drop devices (and any in-flight resolvers) that vanished from the browse set.
        let gone = Set(found.keys).union(resolving.keys).union(browseRecords.keys).subtracting(present)
        for n in gone {
            resolving[n]?.cancel(); resolving[n] = nil
            found[n] = nil
            browseRecords[n] = nil
            changed = true
        }
        if changed { publish() }
    }

    /// Read the stable `pid` (peerId) from a browse result's TXT metadata → 16-hex short key for dedup.
    private static func peerKey(from result: NWBrowser.Result) -> String? {
        guard case let .bonjour(txt) = result.metadata,
              case let .string(pid) = txt.getEntry(for: "pid") else { return nil }
        return shortKey(fromUUID: pid)
    }

    /// Resolve a Bonjour service to a concrete host:port via a short-lived connection, then publish.
    private func resolve(_ endpoint: NWEndpoint, name: String, peerKey: String?) {
        let conn = NWConnection(to: endpoint, using: NWParameters.tcp)
        resolving[name] = conn
        conn.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                var device: Device?
                if let remote = conn.currentPath?.remoteEndpoint,
                   case let .hostPort(host, port) = remote {
                    let hostStr = WirelessDiscovery.string(from: host)
                    if !hostStr.isEmpty {
                        device = Device(id: "mdns:\(name)", name: name, transport: .wireless,
                                        capabilities: .canReceive,
                                        endpoint: .tcp(host: hostStr, port: port.rawValue),
                                        peerKey: peerKey)
                    }
                }
                self.queue.async {
                    // Identity-guard: only clear/replace if THIS conn is still the tracked resolver
                    // (a flapping service may have started a newer one for the same name). Clear
                    // before cancelling so the intentional success cancellation is not retried as a
                    // failure by the .cancelled callback.
                    guard self.resolving[name] === conn else { conn.cancel(); return }
                    self.resolving[name] = nil
                    if let device { self.found[name] = device; self.publish() }
                    conn.cancel()
                }
            case .failed, .cancelled:
                self.scheduleResolutionRetry(name: name, connection: conn)
            default:
                break
            }
        }
        conn.start(queue: queue)
        // Bound the resolve: an unreachable Bonjour record may never reach .ready OR .failed, leaving
        // this connection parked in `resolving` forever so the device never appears (and never retries).
        // On timeout, drop it (identity-guarded) and retry while the service remains present. A
        // browse result need not change after a transient resolver failure, so waiting for another
        // browse callback can otherwise leave a real tablet absent indefinitely.
        queue.asyncAfter(deadline: .now() + 5) { [weak self] in
            guard let self, self.resolving[name] === conn else { return }
            self.scheduleResolutionRetry(name: name, connection: conn)
        }
    }

    private func scheduleResolutionRetry(name: String, connection: NWConnection) {
        guard resolving[name] === connection else { return }
        resolving[name] = nil
        connection.cancel()
        queue.asyncAfter(deadline: .now() + 5) { [weak self] in
            guard let self, self.browser != nil, self.resolving[name] == nil,
                  let record = self.browseRecords[name] else { return }
            self.resolve(record.endpoint, name: name, peerKey: record.peerKey)
        }
    }

    static func browseRecordChanged(
        previousEndpoint: NWEndpoint?,
        currentEndpoint: NWEndpoint,
        previousPeerKey: String?,
        currentPeerKey: String?
    ) -> Bool {
        previousEndpoint != currentEndpoint || previousPeerKey != currentPeerKey
    }

    private func publish() { subject.send(Array(found.values).sorted { $0.name < $1.name }) }

    /// A dial-able string for `TcpTransport`. For IPv6 KEEP the `%zone` — a link-local address
    /// (`fe80::…`, common from Bonjour on a LAN) is undialable without it, and `NWEndpoint.Host`
    /// accepts the zoned form.
    private static func string(from host: NWEndpoint.Host) -> String {
        switch host {
        case .ipv4(let a): return a.debugDescription
        case .ipv6(let a): return a.debugDescription
        case .name(let n, _): return n
        @unknown default: return ""
        }
    }
}
