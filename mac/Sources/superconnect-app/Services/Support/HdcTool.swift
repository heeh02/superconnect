import Foundation

/// Thin wrapper around the HarmonyOS `hdc` CLI: locate it, list connected (wired)
/// devices, and open a USB port-forward for a specific device. Used by `WiredDiscovery`
/// (enumeration) and `HdcFportTunnel` (per-device tunnel).
enum HdcTool {
    private static let isolatedServerPort = "18710"
    private static let isolatedCommands = BridgeCommandRunner(
        label: "hdc",
        environment: isolatedServerEnvironment()
    )
    private static let sharedCommands = BridgeCommandRunner(label: "hdc-shared")
    private static let outputLimit = 65_536
    private static var systemCandidates: [String] {
        [
            "/Applications/DevEco-Studio.app/Contents/sdk/default/openharmony/toolchains/hdc",
            "/Applications/DevEco-Studio.app/Contents/tools/hdc/hdc",
            "\(NSHomeDirectory())/command-line-tools/sdk/default/openharmony/toolchains/hdc",
        ]
    }

    /// Keep Superconnect's bundled HDC server separate from DevEco's server on port 8710.
    /// HDC also uses a TMPDIR-scoped lock file, so changing only the port is insufficient.
    private static func isolatedServerEnvironment() -> [String: String] {
        let fm = FileManager.default
        let temp = fm.temporaryDirectory.appendingPathComponent(
            "superconnect-hdc-\(isolatedServerPort)",
            isDirectory: true
        )
        try? fm.createDirectory(at: temp, withIntermediateDirectories: true)

        var environment = ["OHOS_HDC_SERVER_PORT": isolatedServerPort]
        var isDirectory: ObjCBool = false
        if fm.fileExists(atPath: temp.path, isDirectory: &isDirectory), isDirectory.boolValue {
            environment["TMPDIR"] = temp.path
        }
        return environment
    }

    /// Resolve the hdc binary. Prefer an installed Huawei HDC so the app reuses DevEco's default
    /// server and can see a commercial device already claimed by it. Fall back to the bundled copy
    /// (so the user needs no DevEco install) on Superconnect's isolated server. Bundled hdc uses a
    /// PER-ARCH layout — `hdc/arm64/hdc` and `hdc/x86_64/hdc` — and each
    /// slice of the universal app binary looks in its OWN arch dir (`#if arch`), because an arm64 hdc
    /// cannot run on Intel (Rosetta is x86→arm only) and vice-versa. Falls back to the legacy flat
    /// `hdc/hdc` layout, then to a system hdc (DevEco / HarmonyOS Command Line Tools). If the matching
    /// arch helper is absent from a custom/source build, the matching system hdc is used.
    static func path() -> String? {
        let fm = FileManager.default
        if let system = systemCandidates.first(where: { fm.isExecutableFile(atPath: $0) }) {
            return system
        }
        if let res = Bundle.main.resourceURL {
            #if arch(arm64)
            let archDir = "hdc/arm64"
            #else
            let archDir = "hdc/x86_64"
            #endif
            for rel in ["\(archDir)/hdc", "hdc/hdc"] {   // per-arch first, then legacy flat layout
                let bundled = res.appendingPathComponent(rel).path
                if fm.isExecutableFile(atPath: bundled) {
                    dequarantineBundledIfNeeded(res.appendingPathComponent("hdc").path)   // whole tree (incl. libusb)
                    return bundled
                }
            }
        }
        return nil
    }

    static func usesSharedServer(executable: String) -> Bool {
        systemCandidates.contains(executable)
    }

    private static func runner(for executable: String) -> BridgeCommandRunning {
        usesSharedServer(executable: executable) ? sharedCommands : isolatedCommands
    }

    // A downloaded app's nested binaries can keep the com.apple.quarantine flag, which Gatekeeper
    // uses to block the app from spawning them. Clear it once (best-effort) so the bundled hdc runs
    // without the user having to touch the terminal.
    private static var dequarantined = false
    private static let dequarantineLock = NSLock()
    private static func dequarantineBundledIfNeeded(_ dir: String) {
        dequarantineLock.lock()
        defer { dequarantineLock.unlock() }
        guard !dequarantined else { return }
        dequarantined = true
        _ = isolatedCommands.run(
            executable: "/usr/bin/xattr",
            arguments: ["-dr", "com.apple.quarantine", dir],
            timeout: 2,
            outputLimit: outputLimit
        )
    }

    /// Serials of currently-attached devices (`hdc list targets`). Empty if hdc missing
    /// or nothing connected. "[Empty]" sentinel is filtered out.
    static func listTargets() -> [String] {
        guard let hdc = path() else { return [] }
        return listTargets(executable: hdc, runner: runner(for: hdc))
    }

    static func listTargets(executable: String, runner: BridgeCommandRunning) -> [String] {
        let result = runner.run(
            executable: executable,
            arguments: ["list", "targets"],
            timeout: 1.5,
            outputLimit: outputLimit
        )
        guard result.succeeded else { return [] }
        return result.output
            .split(whereSeparator: { $0 == "\n" || $0 == "\r" })
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("[") && $0 != "Empty" }
    }

    /// The device's friendly market name (e.g. "HUAWEI MatePad Pro") via `param get const.product.name`,
    /// so the wired card shows the real name in the list — not just the hdc serial. nil if unavailable.
    static func deviceName(serial: String) -> String? {
        guard let hdc = path() else { return nil }
        return deviceName(executable: hdc, serial: serial, runner: runner(for: hdc))
    }

    static func deviceName(executable: String, serial: String, runner: BridgeCommandRunning) -> String? {
        let result = runner.run(
            executable: executable,
            arguments: ["-t", serial, "shell", "param", "get", "const.product.name"],
            timeout: 2,
            outputLimit: outputLimit
        )
        guard result.succeeded else { return nil }
        let name = result.output.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = name.lowercased()
        guard !name.isEmpty, !lower.contains("fail"), !lower.contains("error") else { return nil }
        return name
    }

    /// Forward `tcp:<local>` on this Mac to `tcp:<remote>` on the given device. The LOCAL port must be
    /// unique per device (so several tablets don't collide on one Mac, #51); the REMOTE port is the
    /// tablet's fixed listen port inside its own process (same value on every tablet is fine).
    @discardableResult
    static func fport(serial: String, local: UInt16, remote: UInt16) async -> Bool {
        guard let hdc = path() else { return false }
        return await fport(
            executable: hdc,
            serial: serial,
            local: local,
            remote: remote,
            runner: runner(for: hdc)
        )
    }

    static func fport(
        executable: String,
        serial: String,
        local: UInt16,
        remote: UInt16,
        runner: BridgeCommandRunning
    ) async -> Bool {
        let result = await runner.runAsync(
            executable: executable,
            arguments: ["-t", serial, "fport", "tcp:\(local)", "tcp:\(remote)"],
            timeout: 5,
            outputLimit: outputLimit
        )
        // Trust the exit code, and reject explicit failure text — do NOT treat empty stdout as
        // success (on Intel's system hdc a silent failure would otherwise look like a live tunnel,
        // sending us into a connect-retry loop instead of a clear error). (review P3)
        guard result.succeeded else { return false }
        let o = result.output.lowercased()
        return !(o.contains("fail") || o.contains("error") || o.contains("cannot") || o.contains("unable"))
    }

    static func killFport(serial: String, local: UInt16, remote: UInt16) {
        guard let hdc = path() else { return }
        killFport(executable: hdc, serial: serial, local: local, remote: remote,
                  runner: runner(for: hdc))
    }

    static func killFport(
        executable: String,
        serial: String,
        local: UInt16,
        remote: UInt16,
        runner: BridgeCommandRunning
    ) {
        _ = runner.run(
            executable: executable,
            arguments: ["-t", serial, "fport", "rm", "tcp:\(local)", "tcp:\(remote)"],
            timeout: 5,
            outputLimit: outputLimit
        )
    }
}
