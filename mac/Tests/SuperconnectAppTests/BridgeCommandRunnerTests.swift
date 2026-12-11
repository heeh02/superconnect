import XCTest
@testable import superconnect_app_standard

final class BridgeCommandRunnerTests: XCTestCase {
    func testCapturesCombinedOutputAndExitCode() {
        let result = BridgeCommandRunner(label: "test").run(
            executable: "/bin/sh",
            arguments: ["-c", "printf out; printf err >&2; exit 7"],
            timeout: 1,
            outputLimit: 65_536
        )

        XCTAssertEqual(result.exitCode, 7)
        XCTAssertTrue(result.output.contains("out"))
        XCTAssertTrue(result.output.contains("err"))
        XCTAssertFalse(result.timedOut)
    }

    func testTimeoutKillsChildWithinBound() {
        let result = BridgeCommandRunner(label: "test").run(
            executable: "/bin/sh",
            arguments: ["-c", "trap '' TERM; exec sleep 10"],
            timeout: 0.1,
            outputLimit: 65_536
        )

        XCTAssertTrue(result.timedOut)
        XCTAssertLessThan(result.elapsed, 1.0)
    }

    func testOutputIsCappedWhilePipeIsDrained() {
        let result = BridgeCommandRunner(label: "test").run(
            executable: "/bin/sh",
            arguments: ["-c", "yes x | head -c 200000"],
            timeout: 2,
            outputLimit: 65_536
        )

        XCTAssertTrue(result.succeeded)
        XCTAssertLessThanOrEqual(result.output.utf8.count, 65_536)
    }

    func testEnvironmentOverridesAreMergedWithParentEnvironment() {
        let result = BridgeCommandRunner(
            label: "test",
            environment: ["SC_BRIDGE_TEST": "isolated"]
        ).run(
            executable: "/usr/bin/env",
            arguments: [],
            timeout: 1,
            outputLimit: 65_536
        )

        XCTAssertTrue(result.succeeded)
        XCTAssertTrue(result.output.contains("SC_BRIDGE_TEST=isolated"))
        XCTAssertTrue(result.output.contains("PATH="))
    }
}
