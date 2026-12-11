import XCTest
@testable import superconnect_app_standard

final class MacSourceConfigurationResolverTests: XCTestCase {
    private let resolver = MacSourceConfigurationResolver(maxFps: 120)

    func testDisplayAndEncoderCadenceAreIndependent() {
        let caps: [String: Any] = [
            "refreshRate": 60,
            "refreshRateMax": 120,
        ]

        XCTAssertEqual(
            resolver.timingProfile(from: caps, lowLatency: false, codec: nil),
            MacSourceTimingProfile(displayHz: 120, encodeFps: 120)
        )
        XCTAssertEqual(
            resolver.timingProfile(from: caps, lowLatency: true, codec: nil),
            MacSourceTimingProfile(displayHz: 120, encodeFps: 60)
        )
    }

    func testDisplayConfigurationKeepsNativePanelBacking() {
        let caps: [String: Any] = [
            "screenWidth": 2880,
            "screenHeight": 1920,
            "refreshRateMax": 120,
        ]

        let config = resolver.displayConfig(from: caps, lowLatency: false, codec: nil)
        XCTAssertEqual(config.pointWidth, 1440)
        XCTAssertEqual(config.pointHeight, 960)
        XCTAssertEqual(config.scale, 2)
        XCTAssertEqual(config.refreshRate, 120)
    }

    func testMalformedCapabilitiesFailClosedToSafeDefaults() {
        let timing = resolver.timingProfile(
            from: ["refreshRate": -10, "refreshRateMax": 500],
            lowLatency: false,
            codec: nil
        )
        XCTAssertEqual(timing, MacSourceTimingProfile(displayHz: 120, encodeFps: 120))

        let config = resolver.displayConfig(
            from: ["screenWidth": 12, "screenHeight": 8],
            lowLatency: false,
            codec: nil
        )
        XCTAssertEqual(config.pointWidth, 1280)
        XCTAssertEqual(config.pointHeight, 800)
    }
}
