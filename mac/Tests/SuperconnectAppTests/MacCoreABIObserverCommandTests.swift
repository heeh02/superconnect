import XCTest
@testable import superconnect_app_standard

final class MacCoreABIObserverCommandTests: XCTestCase {
    func testOrdinaryArgumentsDoNotRequestObserver() {
        let truncatedNearMatch = String(MacCoreABIObserverCommand.flag.dropLast())
        XCTAssertEqual(
            MacCoreABIObserverCommand.parse(arguments: ["superconnect-app"]),
            .notRequested
        )
        XCTAssertEqual(
            MacCoreABIObserverCommand.parse(arguments: [
                "superconnect-app",
                truncatedNearMatch,
            ]),
            .notRequested
        )
        XCTAssertEqual(
            MacCoreABIObserverCommand.parse(arguments: ["superconnect-app", "--ordinary"]),
            .notRequested
        )
    }

    func testOnlyExactHiddenArgumentsProduceAWriteRequest() {
        XCTAssertEqual(
            MacCoreABIObserverCommand.parse(arguments: [
                "superconnect-app",
                "--superconnect-core-abi-observe-v1",
                "/tmp/report.json",
            ]),
            .write(outputPath: "/tmp/report.json")
        )
    }

    func testMalformedHiddenArgumentsFailClosed() {
        let flag = MacCoreABIObserverCommand.flag
        let invalidArguments = [
            ["superconnect-app", flag],
            ["superconnect-app", "\(flag)=/tmp/report.json"],
            ["superconnect-app", "\(flag)-extra"],
            ["superconnect-app", flag, ""],
            ["superconnect-app", flag, flag],
            ["superconnect-app", flag, "\(flag)-output"],
            ["superconnect-app", flag, "/tmp/report.json", "extra"],
            ["superconnect-app", "extra", flag, "/tmp/report.json"],
            ["superconnect-app", "extra", "\(flag)=/tmp/report.json"],
            ["superconnect-app", flag, "/tmp/report.json\0suffix"],
        ]
        for arguments in invalidArguments {
            XCTAssertEqual(
                MacCoreABIObserverCommand.parse(arguments: arguments),
                .invalid,
                "arguments should fail closed: \(arguments)"
            )
        }
    }

    func testStandardObserverWritesReleaseProofToFreshPath() {
        let output = FileManager.default.temporaryDirectory
            .appendingPathComponent("sc-core-abi-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: output) }
        XCTAssertEqual(
            MacCoreABIObserverCommand.runIfRequested(arguments: [
                "superconnect-app",
                MacCoreABIObserverCommand.flag,
                output.path,
            ]),
            0
        )
        XCTAssertTrue(FileManager.default.fileExists(atPath: output.path))
    }
}
