import XCTest
@testable import superconnect_app_standard

final class FakeBridgeRunner: BridgeCommandRunning {
    struct Call {
        let executable: String
        let arguments: [String]
        let timeout: TimeInterval
        let outputLimit: Int
    }

    var result: BridgeCommandResult
    private(set) var calls: [Call] = []

    init(_ result: BridgeCommandResult) {
        self.result = result
    }

    func run(
        executable: String,
        arguments: [String],
        timeout: TimeInterval,
        outputLimit: Int
    ) -> BridgeCommandResult {
        calls.append(Call(
            executable: executable,
            arguments: arguments,
            timeout: timeout,
            outputLimit: outputLimit
        ))
        return result
    }

    func runAsync(
        executable: String,
        arguments: [String],
        timeout: TimeInterval,
        outputLimit: Int
    ) async -> BridgeCommandResult {
        run(executable: executable, arguments: arguments, timeout: timeout, outputLimit: outputLimit)
    }
}

final class BridgeToolTests: XCTestCase {
    private func result(output: String = "", exitCode: Int32? = 0) -> BridgeCommandResult {
        BridgeCommandResult(
            output: output,
            exitCode: exitCode,
            timedOut: false,
            launchError: nil,
            elapsed: 0
        )
    }

    func testHdcTargetParsingFiltersSentinelsAndUsesListBudget() {
        let runner = FakeBridgeRunner(result(output: "[Empty]\nABC123\n"))

        XCTAssertEqual(HdcTool.listTargets(executable: "/fake/hdc", runner: runner), ["ABC123"])
        XCTAssertEqual(runner.calls.last?.arguments, ["list", "targets"])
        XCTAssertEqual(runner.calls.last?.timeout, 1.5)
        XCTAssertEqual(runner.calls.last?.outputLimit, 65_536)
    }

    func testDevEcoHdcSharesItsServerWhileBundledHdcStaysIsolated() {
        XCTAssertTrue(HdcTool.usesSharedServer(executable:
            "/Applications/DevEco-Studio.app/Contents/sdk/default/openharmony/toolchains/hdc"))
        XCTAssertFalse(HdcTool.usesSharedServer(executable:
            "/Applications/Superconnect.app/Contents/Resources/hdc/arm64/hdc"))
    }

    func testAdbDeviceParsingAllowsColdServerStartupBudget() {
        let runner = FakeBridgeRunner(result(output: "List of devices attached\nA1\tdevice\n"))

        XCTAssertEqual(AdbTool.listDevices(executable: "/fake/adb", runner: runner), ["A1"])
        XCTAssertEqual(runner.calls.last?.arguments, ["devices"])
        XCTAssertEqual(runner.calls.last?.timeout, 5)
        XCTAssertEqual(runner.calls.last?.outputLimit, 65_536)
    }

    func testAdbForwardUsesSelectedSerialAndForwardBudget() async {
        let runner = FakeBridgeRunner(result())

        let succeeded = await AdbTool.forward(
            executable: "/fake/adb",
            serial: "S1",
            local: 50_000,
            remote: 8_888,
            runner: runner
        )

        XCTAssertTrue(succeeded)
        XCTAssertEqual(
            runner.calls.last?.arguments,
            ["-s", "S1", "forward", "tcp:50000", "tcp:8888"]
        )
        XCTAssertEqual(runner.calls.last?.timeout, 5)
    }

    func testHdcForwardRejectsExplicitFailureTextDespiteZeroExit() async {
        let runner = FakeBridgeRunner(result(output: "Error: unable to forward"))

        let succeeded = await HdcTool.fport(
            executable: "/fake/hdc",
            serial: "H1",
            local: 50_001,
            remote: 8_888,
            runner: runner
        )

        XCTAssertFalse(succeeded)
        XCTAssertEqual(
            runner.calls.last?.arguments,
            ["-t", "H1", "fport", "tcp:50001", "tcp:8888"]
        )
        XCTAssertEqual(runner.calls.last?.timeout, 5)
    }

    func testPropertyAndRemoveCommandsUseBoundedBudgets() {
        let hdc = FakeBridgeRunner(result(output: "MatePad Pro\n"))
        let adb = FakeBridgeRunner(result())

        XCTAssertEqual(
            HdcTool.deviceName(executable: "/fake/hdc", serial: "H1", runner: hdc),
            "MatePad Pro"
        )
        HdcTool.killFport(
            executable: "/fake/hdc",
            serial: "H1",
            local: 50_001,
            remote: 8_888,
            runner: hdc
        )
        AdbTool.removeForward(executable: "/fake/adb", serial: "A1", local: 50_002, runner: adb)

        XCTAssertEqual(hdc.calls.first?.timeout, 2)
        XCTAssertEqual(hdc.calls.last?.timeout, 5)
        XCTAssertEqual(adb.calls.last?.timeout, 5)
    }
}
