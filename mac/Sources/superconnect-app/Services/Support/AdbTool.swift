import Foundation

/// Thin wrapper around the Android `adb` CLI — the wired bridge for ANDROID tablets (Huawei Android /
/// generic Android), mirroring `HdcTool` for HarmonyOS. Locate adb, list authorized devices, read a
/// friendly name, and open a USB port-forward. Used by `AndroidWiredDiscovery` (enumeration) and
/// `AdbFportTunnel` (per-device tunnel). adb's wire to the device-side adbd is brand-agnostic, so one
/// path covers every Android tablet; brand-specific niceties (names, etc.) layer on top later.
enum AdbTool {
    private static let commands = BridgeCommandRunner(label: "adb")
    private static let outputLimit = 65_536

    /// Resolve the adb binary. Prefer a copy bundled in the app (self-contained, no Android SDK needed);
    /// platform-tools' adb is a UNIVERSAL macOS binary, so a single `adb/adb` serves both arches (no
    /// per-arch split like hdc). Falls back to a system adb (Android SDK platform-tools / Homebrew).
    static func path() -> String? {
        let fm = FileManager.default
        if let res = Bundle.main.resourceURL {
            for rel in ["adb/adb", "adb/\(archDir)/adb"] {   // flat (universal) first, then a per-arch dir
                let bundled = res.appendingPathComponent(rel).path
                if fm.isExecutableFile(atPath: bundled) {
                    dequarantineBundledIfNeeded(res.appendingPathComponent("adb").path)
                    return bundled
                }
            }
        }
        let candidates = [
            "\(NSHomeDirectory())/Library/Android/sdk/platform-tools/adb",
            "/opt/homebrew/bin/adb",
            "/usr/local/bin/adb",
        ]
        return candidates.first { fm.isExecutableFile(atPath: $0) }
    }

    #if arch(arm64)
    private static let archDir = "arm64"
    #else
    private static let archDir = "x86_64"
    #endif

    /// Serials of currently-attached, AUTHORIZED devices (`adb devices`). Skips the header and any
    /// `offline`/`unauthorized` entries (those can't be forwarded; the user must accept the RSA prompt).
    static func listDevices() -> [String] {
        guard let adb = path() else { return [] }
        return listDevices(executable: adb, runner: commands)
    }

    static func listDevices(executable: String, runner: BridgeCommandRunning) -> [String] {
        let result = runner.run(
            executable: executable,
            arguments: ["devices"],
            // The first invocation also boots adb's local server. On a cold Mac that handshake
            // can take several seconds; a shorter limit kills the client before its ACK and can
            // make the discovery timer spawn a fresh server forever.
            timeout: 5,
            outputLimit: outputLimit
        )
        guard result.succeeded else { return [] }
        return result.output
            .split(whereSeparator: { $0 == "\n" || $0 == "\r" })
            .dropFirst()                                   // "List of devices attached"
            .compactMap { line -> String? in
                let cols = line.split(whereSeparator: { $0 == "\t" || $0 == " " }).map(String.init)
                guard cols.count >= 2, cols[1] == "device" else { return nil }   // only ready devices
                return cols[0]
            }
    }

    /// A friendly device name: Huawei's `ro.product.marketname` (e.g. "HUAWEI MatePad 11.5") when
    /// present, else the generic `ro.product.model`. nil if adb can't read it.
    static func deviceName(serial: String) -> String? {
        guard let adb = path() else { return nil }
        return deviceName(executable: adb, serial: serial, runner: commands)
    }

    static func deviceName(executable: String, serial: String, runner: BridgeCommandRunning) -> String? {
        for prop in ["ro.product.marketname", "ro.config.marketing_name", "ro.product.model"] {
            let result = runner.run(
                executable: executable,
                arguments: ["-s", serial, "shell", "getprop", prop],
                timeout: 2,
                outputLimit: outputLimit
            )
            let name = result.output.trimmingCharacters(in: .whitespacesAndNewlines)
            if result.succeeded, !name.isEmpty, !name.lowercased().contains("error") { return name }
        }
        return nil
    }

    /// Forward `tcp:<local>` on this Mac to `tcp:<remote>` on the device. LOCAL is unique per device
    /// (several tablets on one Mac, #51); REMOTE is the Android receiver's fixed listen port.
    @discardableResult
    static func forward(serial: String, local: UInt16, remote: UInt16) async -> Bool {
        guard let adb = path() else { return false }
        return await forward(
            executable: adb,
            serial: serial,
            local: local,
            remote: remote,
            runner: commands
        )
    }

    static func forward(
        executable: String,
        serial: String,
        local: UInt16,
        remote: UInt16,
        runner: BridgeCommandRunning
    ) async -> Bool {
        let result = await runner.runAsync(
            executable: executable,
            arguments: ["-s", serial, "forward", "tcp:\(local)", "tcp:\(remote)"],
            timeout: 5,
            outputLimit: outputLimit
        )
        guard result.succeeded else { return false }
        let o = result.output.lowercased()
        return !(o.contains("fail") || o.contains("error") || o.contains("cannot") || o.contains("unable"))
    }

    static func removeForward(serial: String, local: UInt16) {
        guard let adb = path() else { return }
        removeForward(executable: adb, serial: serial, local: local, runner: commands)
    }

    // MARK: - quarantine + process helpers (same shape as HdcTool)

    private static var dequarantined = false
    private static let dequarantineLock = NSLock()
    private static func dequarantineBundledIfNeeded(_ dir: String) {
        dequarantineLock.lock()
        defer { dequarantineLock.unlock() }
        guard !dequarantined else { return }
        dequarantined = true
        _ = commands.run(
            executable: "/usr/bin/xattr",
            arguments: ["-dr", "com.apple.quarantine", dir],
            timeout: 2,
            outputLimit: outputLimit
        )
    }

    static func removeForward(
        executable: String,
        serial: String,
        local: UInt16,
        runner: BridgeCommandRunning
    ) {
        _ = runner.run(
            executable: executable,
            arguments: ["-s", serial, "forward", "--remove", "tcp:\(local)"],
            timeout: 5,
            outputLimit: outputLimit
        )
    }
}
