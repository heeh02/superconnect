import Combine

/// The discovery seam — finds peers reachable over ONE transport kind. Distinct from the
/// byte-pipe `Transport` in SuperconnectCore. Long-lived; republishes the full current
/// set whenever it changes. `DeviceStore` merges several of these.
protocol DeviceDiscovery: AnyObject {
    var kind: TransportKind { get }
    var devices: AnyPublisher<[Device], Never> { get }
    func start()
    func stop()
}

/// Discovery sources whose endpoint observations can be invalidated and reacquired after a
/// network-path generation change. Manual entries and wired bridge scans intentionally do not conform.
protocol RefreshableDeviceDiscovery: DeviceDiscovery {
    func refresh()
}

/// Discovery that may trigger the macOS Bluetooth authorization prompt. It remains inert during
/// normal app startup and may be activated only by an explicit user action.
protocol BluetoothDeviceDiscovery: DeviceDiscovery {
    func enableBluetoothDiscovery()
}
