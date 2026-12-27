import Foundation
import Combine

/// Manual WIRELESS discovery: a user-curated list of tablet IPs — the fallback for networks where
/// mDNS/Bonjour is blocked (the auto path is `WirelessDiscovery`, Inc4). Each entry is published as
/// one `.wireless` `Device` with a `.tcp(host,port)` endpoint, so connecting reuses the EXISTING
/// path unchanged (`DirectTunnel` → `TcpTransport` → `HostConnection`) — no new connection code.
/// Persisted in UserDefaults so added tablets survive relaunch. Lives in Discovery/Wireless/ beside
/// the mDNS source; the wired path knows nothing about it.
final class ManualDiscovery: DeviceDiscovery {
    let kind: TransportKind = .wireless

    private struct Entry: Decodable { let host: String; let port: UInt16 }

    private static let defaultsKey = "sc.manualWirelessDevices"
    private let subject = CurrentValueSubject<[Device], Never>([])
    private let lock = NSLock()
    private let defaults: UserDefaults
    private var entries: [ManualWirelessEndpoint]

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        entries = ManualDiscovery.load(from: defaults)
    }

    var devices: AnyPublisher<[Device], Never> { subject.eraseToAnyPublisher() }

    func start() { publish() }   // emit the persisted set immediately
    func stop() {}

    /// Stable id for a manual entry (so the coordinator/store key on it consistently).
    static func deviceID(host: String, port: UInt16) -> String { "manual:\(host):\(port)" }

    /// Invalid input changes neither persisted devices nor the current publication.
    func add(_ text: String) -> Bool {
        guard let endpoint = ManualWirelessEndpoint(text) else { return false }
        lock.lock()
        if !entries.contains(endpoint) {
            entries.append(endpoint)
            save()
        }
        lock.unlock()
        publish()
        return true
    }

    func remove(id: String) {
        lock.lock()
        entries.removeAll { ManualDiscovery.deviceID(host: $0.host, port: $0.port) == id }
        save()
        lock.unlock()
        publish()
    }

    // MARK: - internals

    private func publish() {
        lock.lock(); let snapshot = entries; lock.unlock()
        let devs = snapshot.map { e in
            Device(id: ManualDiscovery.deviceID(host: e.host, port: e.port),
                   name: "无线 · " + e.displayAddress,
                   transport: .wireless,
                   capabilities: .canReceive,            // tablet receives; Mac hosts (today)
                   endpoint: .tcp(host: e.host, port: e.port))
        }
        subject.send(devs)
    }

    /// MUST be called under `lock`.
    private func save() {
        if let data = try? JSONEncoder().encode(entries) {
            defaults.set(data, forKey: ManualDiscovery.defaultsKey)
        }
    }

    private static func load(from defaults: UserDefaults) -> [ManualWirelessEndpoint] {
        guard let data = defaults.data(forKey: defaultsKey),
              let entries = try? JSONDecoder().decode([Entry].self, from: data) else { return [] }
        var seen = Set<ManualWirelessEndpoint>()
        return entries.compactMap { entry in
            guard let endpoint = ManualWirelessEndpoint(storedHost: entry.host, port: entry.port),
                  seen.insert(endpoint).inserted else { return nil }
            return endpoint
        }
    }
}
