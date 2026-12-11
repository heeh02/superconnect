import Foundation
import XCTest
@testable import superconnect_app_standard

final class MacPermissionObserverCommandTests: XCTestCase {
    func testOrdinaryArgumentsDoNotRequestPermissionObservation() {
        let truncated = String(MacPermissionObserverCommand.flag.dropLast())
        XCTAssertEqual(
            MacPermissionObserverCommand.parse(arguments: ["superconnect-app"]),
            .notRequested
        )
        XCTAssertEqual(
            MacPermissionObserverCommand.parse(arguments: ["superconnect-app", truncated]),
            .notRequested
        )
        XCTAssertEqual(
            MacPermissionObserverCommand.parse(arguments: ["superconnect-app", "--ordinary"]),
            .notRequested
        )
    }

    func testOnlyExactHiddenFlagRequestsPermissionObservation() {
        XCTAssertEqual(
            MacPermissionObserverCommand.parse(arguments: [
                "superconnect-app",
                MacPermissionObserverCommand.flag,
            ]),
            .observe
        )
    }

    func testMalformedPermissionObservationFailsClosed() {
        let flag = MacPermissionObserverCommand.flag
        let invalidArguments = [
            ["superconnect-app", "\(flag)=1"],
            ["superconnect-app", "\(flag)-extra"],
            ["superconnect-app", flag, "extra"],
            ["superconnect-app", "extra", flag],
            ["superconnect-app", "extra", "\(flag)=1"],
        ]
        for arguments in invalidArguments {
            XCTAssertEqual(
                MacPermissionObserverCommand.parse(arguments: arguments),
                .invalid,
                "arguments should fail closed: \(arguments)"
            )
        }
    }

    func testObservationWritesDeterministicReadOnlyIdentityReport() throws {
        var output = Data()
        let result = MacPermissionObserverCommand.runIfRequested(
            arguments: ["superconnect-app", MacPermissionObserverCommand.flag],
            status: { (screenRecording: true, accessibility: false) },
            infoDictionary: [
                "SuperconnectBuildGitCommit": String(repeating: "a", count: 40),
                "SuperconnectBuildGitDirty": false,
                "SuperconnectSigningMode": "apple-team",
            ],
            bundleIdentifier: "com.superconnect.mac",
            executablePath: "/Applications/Superconnect.app/Contents/MacOS/superconnect",
            permissionAuthority: { true },
            write: { output = $0 }
        )

        XCTAssertEqual(result, 0)
        let report = try JSONDecoder().decode(MacPermissionObservationV1.self, from: output)
        XCTAssertEqual(report.contract, "superconnect.mac-permission-observation-v1")
        XCTAssertEqual(report.bundleIdentifier, "com.superconnect.mac")
        XCTAssertEqual(
            report.executablePath,
            "/Applications/Superconnect.app/Contents/MacOS/superconnect"
        )
        XCTAssertEqual(report.buildGitCommit, String(repeating: "a", count: 40))
        XCTAssertEqual(report.buildGitDirty, false)
        XCTAssertEqual(report.signingMode, "apple-team")
        XCTAssertEqual(report.processContext, "launch-services-app")
        XCTAssertTrue(report.permissionValuesAuthoritative)
        XCTAssertTrue(report.screenRecording)
        XCTAssertFalse(report.accessibility)
        XCTAssertTrue(output.last == 0x0A)
    }

    func testDirectParentContextFailsPermissionValuesClosed() throws {
        var statusRead = false
        var output = Data()
        let result = MacPermissionObserverCommand.runIfRequested(
            arguments: ["superconnect-app", MacPermissionObserverCommand.flag],
            status: {
                statusRead = true
                return (screenRecording: true, accessibility: true)
            },
            infoDictionary: [:],
            bundleIdentifier: "com.superconnect.mac",
            executablePath: "/Applications/Superconnect.app/Contents/MacOS/superconnect",
            permissionAuthority: { false },
            write: { output = $0 }
        )
        XCTAssertEqual(result, 0)
        XCTAssertFalse(statusRead)
        let report = try JSONDecoder().decode(MacPermissionObservationV1.self, from: output)
        XCTAssertEqual(report.processContext, "unverified-parent-process")
        XCTAssertFalse(report.permissionValuesAuthoritative)
        XCTAssertFalse(report.screenRecording)
        XCTAssertFalse(report.accessibility)
    }

    func testObservationWriteFailureReturnsIoError() {
        let result = MacPermissionObserverCommand.runIfRequested(
            arguments: ["superconnect-app", MacPermissionObserverCommand.flag],
            status: { (screenRecording: false, accessibility: false) },
            infoDictionary: [:],
            bundleIdentifier: nil,
            executablePath: nil,
            permissionAuthority: { true },
            write: { _ in throw SyntheticError() }
        )
        XCTAssertEqual(result, 74)
    }

    private struct SyntheticError: Error {}
}
