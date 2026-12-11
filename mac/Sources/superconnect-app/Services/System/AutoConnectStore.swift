import Foundation

/// Remembers the last device the user explicitly connected, so the app can
/// auto-connect to it on the next launch (headless Mac mini: boot → tablet becomes the screen).
///
/// Leaf module — it only reads/writes `UserDefaults`. The auto-connect ENABLED flag lives on
/// `AppViewModel` (same pattern as the other settings); this store holds only the TARGET. Matching is
/// by `Device.id` against the LIVE discovered list, so we only ever connect to a device discovery
/// actually re-emits — never a synthesized phantom (no stale-endpoint dial).
struct AutoConnectStore {
    /// The minimal remembered identity: `id` matches discovery; `name` drives the settings hint shown
    /// before the device reappears. We deliberately do NOT persist the endpoint or the BLE pairing
    /// token (the token is proximity-trust state — keeping it out of plaintext defaults preserves the
    /// "Mac only auto-trusts a physically-near tablet" property).
    struct Target: Codable, Hashable {
        let id: String
        let name: String
    }

    private let targetKey = "sc.autoConnectTarget"
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    var target: Target? {
        guard let data = defaults.data(forKey: targetKey) else { return nil }
        return try? JSONDecoder().decode(Target.self, from: data)
    }

    /// Record `device` as the auto-connect target (called when the user explicitly connects).
    func remember(id: String, name: String) {
        guard let data = try? JSONEncoder().encode(Target(id: id, name: name)) else { return }
        defaults.set(data, forKey: targetKey)
    }

    func clear() { defaults.removeObject(forKey: targetKey) }
}
