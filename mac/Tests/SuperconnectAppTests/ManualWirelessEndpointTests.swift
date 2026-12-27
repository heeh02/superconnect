import Combine
import Foundation
import XCTest
@testable import superconnect_app_standard

final class ManualWirelessEndpointTests: XCTestCase {
    func testExistingIPv4AndHostnameFormsRetainTheirPorts() throws {
        let cases: [(String, String, UInt16)] = [
            (" 192.168.1.5\n", "192.168.1.5", 8888),
            ("192.168.1.5:9000", "192.168.1.5", 9000),
            ("Tablet-1.local", "Tablet-1.local", 8888),
            ("tablet.local.:1", "tablet.local.", 1),
            ("localhost:65535", "localhost", 65535),
        ]
        for (text, host, port) in cases {
            let endpoint = try XCTUnwrap(ManualWirelessEndpoint(text), text)
            XCTAssertEqual(endpoint.host, host)
            XCTAssertEqual(endpoint.port, port)
            XCTAssertEqual(ManualWirelessEndpoint(endpoint.displayAddress), endpoint)
        }
    }

    func testOnlyBracketsSeparateAnIPv6AddressFromAnExplicitPort() throws {
        let cases: [(String, String, UInt16)] = [
            ("::1", "::1", 8888),
            ("2001:db8::1:9000", "2001:db8::1:9000", 8888),
            ("[2001:db8::1]:9000", "2001:db8::1", 9000),
            ("[::1]", "::1", 8888),
            ("::ffff:192.0.2.1", "::ffff:192.0.2.1", 8888),
            ("fe80::1%en0", "fe80::1%en0", 8888),
            ("[fe80::1%en0]:8895", "fe80::1%en0", 8895),
            ("[fe80::2%4]:443", "fe80::2%4", 443),
        ]
        for (text, host, port) in cases {
            let endpoint = try XCTUnwrap(ManualWirelessEndpoint(text), text)
            XCTAssertEqual(endpoint.host, host)
            XCTAssertEqual(endpoint.port, port)
            XCTAssertEqual(ManualWirelessEndpoint(endpoint.displayAddress), endpoint)
        }
    }

    func testInvalidAddressOrPortNeverFallsBackToAnotherHost() {
        for text in [
            "", " \n", ":8888", "tablet:", "tablet:0", "tablet:-1", "tablet:+1",
            "tablet:65536", "tablet:８８８８", "tablet: 9000", "tablet:abc", "tablet:90:01",
            "tablet..local", "-tablet.local", "host name", "192.0.2.256", "127.1",
            "192.0.2.1:0", "https://tablet.local:8888", "tablet.local/path", "name@host",
            "2001:db8:", "::1\0other", "[::1", "[::1]:", "[::1]extra", "[::1]:0",
            "[::1]:65536", "[127.0.0.1]:123", "[]", "[:::]", "[host]:8888",
            "fe80::1%", "fe80::1%en0%en1", "fe80::1%en0:9000", "fe80::1%en 0",
        ] {
            XCTAssertNil(ManualWirelessEndpoint(text), text)
        }
    }

    func testManualDiscoveryPublishesDialableEndpointsAndRejectsWithoutMutation() throws {
        let suite = "ManualWirelessEndpointTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let source = ManualDiscovery(defaults: defaults)
        var publications: [[Device]] = []
        let observer = source.devices.sink { publications.append($0) }
        defer { observer.cancel() }
        source.start()
        XCTAssertTrue(source.add("[fe80::1%en0]:8895"))
        XCTAssertTrue(source.add("2001:db8::1"))
        XCTAssertTrue(source.add("[2001:db8::1]:8888"))
        let devices = try XCTUnwrap(publications.last)
        XCTAssertEqual(devices.map(\.endpoint), [
            .tcp(host: "fe80::1%en0", port: 8895),
            .tcp(host: "2001:db8::1", port: 8888),
        ])
        XCTAssertEqual(devices.first?.id, "manual:fe80::1%en0:8895")
        XCTAssertEqual(devices.first?.name, "无线 · [fe80::1%en0]:8895")
        XCTAssertTrue(devices.allSatisfy { $0.pairingToken == nil && $0.peerKey == nil })

        let saved = try XCTUnwrap(defaults.data(forKey: "sc.manualWirelessDevices"))
        let count = publications.count
        XCTAssertFalse(source.add("tablet:65536"))
        XCTAssertEqual(publications.count, count)
        XCTAssertEqual(defaults.data(forKey: "sc.manualWirelessDevices"), saved)

        let restored = ManualDiscovery(defaults: defaults)
        var latest: [Device] = []
        let restoredObserver = restored.devices.sink { latest = $0 }
        defer { restoredObserver.cancel() }
        restored.start()
        XCTAssertEqual(latest, devices)
        restored.remove(id: "manual:fe80::1%en0:8895")
        XCTAssertEqual(latest.map(\.endpoint), [.tcp(host: "2001:db8::1", port: 8888)])
    }

    func testLegacyBracketsNormalizeWhileMalformedNeighborsStayOutOfDiscovery() throws {
        let suite = "ManualWirelessEndpointTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let data = Data("""
        [{"host":"192.168.1.5","port":8888},{"host":"tablet","port":0},
         {"host":"[::1]","port":8895},{"host":"::1","port":8895},
         {"host":"2001:db8:","port":1},{"host":"tablet:99999","port":8888}]
        """.utf8)
        defaults.set(data, forKey: "sc.manualWirelessDevices")
        let source = ManualDiscovery(defaults: defaults)
        var latest: [Device] = []
        let observer = source.devices.sink { latest = $0 }
        defer { observer.cancel() }
        source.start()
        XCTAssertEqual(latest.map(\.id), ["manual:192.168.1.5:8888", "manual:::1:8895"])
        XCTAssertEqual(defaults.data(forKey: "sc.manualWirelessDevices"), data)
    }
}
