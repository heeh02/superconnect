import Combine
import Network
import XCTest
@testable import superconnect_app_standard

/// Controllable fake source: republish whatever set the test wants, whenever it wants.
private final class FakeDiscovery: DeviceDiscovery {
    let kind: TransportKind
    private let subject = CurrentValueSubject<[Device], Never>([])
    private(set) var startCount = 0
    private(set) var stopCount = 0

    init(kind: TransportKind = .wireless) { self.kind = kind }

    var devices: AnyPublisher<[Device], Never> { subject.eraseToAnyPublisher() }
    func start() { startCount += 1 }
    func stop() { stopCount += 1 }
    func publish(_ devices: [Device]) { subject.send(devices) }
}

private final class FakeBluetoothDiscovery: BluetoothDeviceDiscovery {
    let kind: TransportKind = .wireless
    private let subject = CurrentValueSubject<[Device], Never>([])
    private(set) var startCount = 0
    private(set) var enableCount = 0

    var devices: AnyPublisher<[Device], Never> { subject.eraseToAnyPublisher() }
    func start() { startCount += 1 }
    func stop() {}
    func enableBluetoothDiscovery() { enableCount += 1 }
}

private final class FakeRefreshableDiscovery: RefreshableDeviceDiscovery {
    let kind: TransportKind = .wireless
    private let subject = CurrentValueSubject<[Device], Never>([])
    private(set) var refreshCount = 0
    var onRefresh: (() -> Void)?

    var devices: AnyPublisher<[Device], Never> { subject.eraseToAnyPublisher() }
    func start() {}
    func stop() {}
    func refresh() { refreshCount += 1; onRefresh?() }
    func publish(_ devices: [Device]) { subject.send(devices) }
}

@MainActor
final class DeviceStoreTests: XCTestCase {
    private func wirelessDevice(id: String, host: String, port: UInt16 = 8_888, peerKey: String? = nil) -> Device {
        Device(id: id, name: id, transport: .wireless, capabilities: .canReceive,
               endpoint: .tcp(host: host, port: port), peerKey: peerKey)
    }

    /// DeviceStore delivers source updates via RunLoop.main — spin it so the merge has run.
    private func pump() {
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
    }

    func testStartLeavesBluetoothInactiveAndStartsOtherSources() {
        let wired = FakeDiscovery(kind: .wired)
        let mdns = FakeDiscovery()
        let bluetooth = FakeBluetoothDiscovery()
        let store = DeviceStore(sources: [wired, mdns, bluetooth])

        store.start()

        XCTAssertEqual(wired.startCount, 1)
        XCTAssertEqual(mdns.startCount, 1)
        XCTAssertEqual(bluetooth.startCount, 0)
        XCTAssertEqual(bluetooth.enableCount, 0)
        XCTAssertFalse(store.bluetoothDiscoveryEnabled)
        store.stop()
    }

    func testExplicitBluetoothEnableIsIdempotent() {
        let automatic = FakeDiscovery()
        let bluetooth = FakeBluetoothDiscovery()
        let store = DeviceStore(sources: [automatic, bluetooth])
        store.start()

        store.enableBluetoothDiscovery()
        store.enableBluetoothDiscovery()

        XCTAssertEqual(automatic.startCount, 1)
        XCTAssertEqual(bluetooth.startCount, 0)
        XCTAssertEqual(bluetooth.enableCount, 1)
        XCTAssertTrue(store.bluetoothDiscoveryEnabled)
        store.stop()
    }

    func testSameLinkLocalAddressOnDifferentInterfacesKeepsDistinctCards() {
        let source = FakeDiscovery()
        let store = DeviceStore(sources: [source])
        store.start()
        defer { store.stop() }

        let manual = wirelessDevice(id: "manual:fe80::1%en0:8888", host: "fe80::1%en0")
        let elsewhere = wirelessDevice(id: "mdns:Other", host: "fe80::1%en1", peerKey: "0123456789abcdef")
        let same = wirelessDevice(id: "mdns:Same", host: "FE80::1%en0")
        source.publish([manual, same, elsewhere])
        pump()

        XCTAssertEqual(Set(store.devices.map(\.id)), Set([manual.id, elsewhere.id]))
        XCTAssertEqual(store.devices.first { $0.id == manual.id }?.endpoint, manual.endpoint)
        XCTAssertNil(store.devices.first { $0.id == manual.id }?.peerKey)
    }

    func testMatchingPeerKeyStillMergesScopedAddressesAcrossInterfaces() {
        let source = FakeDiscovery()
        let store = DeviceStore(sources: [source])
        store.start()
        defer { store.stop() }
        let peer = "0123456789abcdef"
        source.publish([
            wirelessDevice(id: "mdns:Tablet", host: "fe80::1%en0", peerKey: peer),
            wirelessDevice(id: "ble:Tablet", host: "fe80::1%en1", peerKey: peer),
        ])
        pump()
        XCTAssertEqual(store.devices.count, 1)
        XCTAssertEqual(store.devices.first?.peerKey, peer)
    }

    /// A connected card's snapshot goes stale when the tablet re-resolves under the SAME id
    /// (mDNS remove+add with the new IP): the refresher must hand back the new endpoint.
    func testCurrentEndpointRefreshesSameIdCard() {
        let source = FakeDiscovery()
        let store = DeviceStore(sources: [source])
        store.start()
        let stale = wirelessDevice(id: "mdns:MatePad", host: "192.168.1.23", peerKey: "0123456789abcdef")

        source.publish([wirelessDevice(id: "mdns:MatePad", host: "192.168.3.45", peerKey: "0123456789abcdef")])
        pump()

        XCTAssertEqual(store.currentEndpoint(for: stale), .tcp(host: "192.168.3.45", port: 8_888))
        store.stop()
    }

    /// Same address is still fresh when the current discovery state observed it again.
    func testCurrentEndpointReturnsFreshSameAddress() {
        let source = FakeDiscovery()
        let store = DeviceStore(sources: [source])
        store.start()
        let device = wirelessDevice(id: "mdns:MatePad", host: "192.168.1.23", peerKey: "0123456789abcdef")

        source.publish([device])
        pump()

        XCTAssertEqual(store.currentEndpoint(for: device), device.endpoint)
        store.stop()
    }

    /// The mDNS card vanished (subnet change) but the BLE sibling still advertises the SAME tablet
    /// (shared peerKey) at its NEW address: fall back to the sibling's endpoint.
    func testCurrentEndpointFallsBackToPeerKeySibling() {
        let mdns = FakeDiscovery()
        let ble = FakeDiscovery()
        let store = DeviceStore(sources: [mdns, ble])
        store.start()
        let stale = wirelessDevice(id: "mdns:MatePad", host: "192.168.1.23", peerKey: "0123456789abcdef")

        mdns.publish([])   // mDNS lost after the network switch
        ble.publish([wirelessDevice(id: "ble:AA-BB", host: "10.8.69.185", port: 8_889, peerKey: "0123456789abcdef")])
        pump()

        XCTAssertEqual(store.currentEndpoint(for: stale), .tcp(host: "10.8.69.185", port: 8_889))
        store.stop()
    }

    /// A sticky manual representative may inherit the tablet peerKey while its underlying manual
    /// source still has the old address. A newly resolved mDNS sibling must outrank that exact-id value.
    func testChangedPeerSiblingOutranksExactStickyManualEndpoint() {
        let manual = FakeDiscovery()
        let mdns = FakeDiscovery()
        let store = DeviceStore(sources: [manual, mdns])
        store.start()
        let stale = wirelessDevice(
            id: "manual:192.168.1.23:8888", host: "192.168.1.23",
            peerKey: "0123456789abcdef")

        manual.publish([wirelessDevice(id: stale.id, host: "192.168.1.23")])
        pump()
        XCTAssertNil(store.currentEndpoint(for: stale))

        mdns.publish([wirelessDevice(
            id: "mdns:MatePad", host: "10.8.69.185", peerKey: "0123456789abcdef")])
        pump()

        XCTAssertEqual(store.currentEndpoint(for: stale), .tcp(host: "10.8.69.185", port: 8_888))
        store.stop()
    }

    /// No source knows the device at all ⇒ nil (wired cards with no peerKey always land here).
    func testCurrentEndpointNilWhenUnknown() {
        let source = FakeDiscovery()
        let store = DeviceStore(sources: [source])
        store.start()
        let device = Device(id: "SERIAL-1", name: "wired", transport: .wired,
                            capabilities: .canReceive, endpoint: .wiredHdc(serial: "SERIAL-1", port: 8_888))

        source.publish([])
        pump()

        XCTAssertNil(store.currentEndpoint(for: device))
        store.stop()
    }

    func testRefreshEndpointAcceptsSameAddressOnlyAfterRepublish() async {
        let source = FakeRefreshableDiscovery()
        let store = DeviceStore(
            sources: [source], wirelessRefreshPollAttempts: 40,
            wirelessRefreshPollNanoseconds: 1_000_000)
        let device = wirelessDevice(
            id: "mdns:MatePad", host: "192.168.1.23", peerKey: "0123456789abcdef")
        store.start(); source.publish([device]); pump()
        source.onRefresh = { source.publish([device]) }

        let refreshed = await store.refreshEndpoint(for: device)
        XCTAssertEqual(refreshed, device.endpoint)
        XCTAssertEqual(source.refreshCount, 1)
        store.stop()
    }

    func testRefreshEndpointMovesAToBAndNeverFallsBackWhenBDisappears() async {
        let source = FakeRefreshableDiscovery()
        let store = DeviceStore(
            sources: [source], wirelessRefreshPollAttempts: 5,
            wirelessRefreshPollNanoseconds: 1_000_000)
        let a = wirelessDevice(
            id: "mdns:MatePad", host: "192.168.1.23", peerKey: "0123456789abcdef")
        let b = wirelessDevice(
            id: a.id, host: "10.8.69.185", peerKey: "0123456789abcdef")
        store.start(); source.publish([a]); pump()
        source.onRefresh = { source.publish([b]) }
        let moved = await store.refreshEndpoint(for: a)
        XCTAssertEqual(moved, b.endpoint)

        source.onRefresh = nil
        let missing = await store.refreshEndpoint(for: a)
        XCTAssertNil(missing)
        XCTAssertEqual(source.refreshCount, 2)
        store.stop()
    }

    func testConcurrentRecoveryGenerationsCoalesceOneNativeRefresh() async {
        let source = FakeRefreshableDiscovery()
        let store = DeviceStore(
            sources: [source], wirelessRefreshPollAttempts: 100,
            wirelessRefreshPollNanoseconds: 1_000_000)
        let device = wirelessDevice(
            id: "mdns:MatePad", host: "192.168.1.23", peerKey: "0123456789abcdef")
        store.start(); source.publish([device]); pump()
        source.onRefresh = {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.01) { source.publish([device]) }
        }

        async let first = store.refreshEndpoint(for: device)
        async let second = store.refreshEndpoint(for: device)
        let results = await (first, second)
        XCTAssertEqual(results.0, device.endpoint)
        XCTAssertEqual(results.1, device.endpoint)
        XCTAssertEqual(source.refreshCount, 1)
        store.stop()
    }

    func testWirelessBrowseEndpointChangesRequireResolutionRefresh() {
        let first = NWEndpoint.hostPort(
            host: .ipv4(IPv4Address("192.168.1.20")!), port: .init(rawValue: 8_888)!)
        let second = NWEndpoint.hostPort(
            host: .ipv4(IPv4Address("192.168.1.21")!), port: .init(rawValue: 8_888)!)

        XCTAssertFalse(WirelessDiscovery.browseRecordChanged(
            previousEndpoint: first, currentEndpoint: first,
            previousPeerKey: "tablet-a", currentPeerKey: "tablet-a"))
        XCTAssertTrue(WirelessDiscovery.browseRecordChanged(
            previousEndpoint: first, currentEndpoint: second,
            previousPeerKey: "tablet-a", currentPeerKey: "tablet-a"))
        XCTAssertTrue(WirelessDiscovery.browseRecordChanged(
            previousEndpoint: first, currentEndpoint: first,
            previousPeerKey: "tablet-a", currentPeerKey: "tablet-b"))
    }
}
