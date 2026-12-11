import Foundation

/// Discovery supplies connection candidates, but an established connection owns its last-known
/// device snapshot. Retain the latest discovery snapshot and merge both sources whenever either
/// changes, so transient discovery loss cannot remove a live card and disconnect can clear it.
struct DeviceListProjection {
    private var discovered: [Device] = []

    mutating func updateDiscovered(_ devices: [Device]) {
        discovered = devices
    }

    func devices(managed: [Device]) -> [Device] {
        Self.merge(discovered: discovered, managed: managed)
    }

    static func merge(discovered: [Device], managed: [Device]) -> [Device] {
        var byID = Dictionary(uniqueKeysWithValues: managed.map { ($0.id, $0) })
        for device in discovered { byID[device.id] = device }
        return byID.values.sorted { lhs, rhs in
            lhs.name == rhs.name ? lhs.id < rhs.id : lhs.name < rhs.name
        }
    }
}
