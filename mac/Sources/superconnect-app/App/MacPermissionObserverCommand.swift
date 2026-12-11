import Foundation
import Darwin

enum MacPermissionObserverRequest: Equatable {
    case notRequested
    case invalid
    case observe
}

/// Read-only TCC preflight report emitted by the exact executable identity being inspected.
/// This is diagnostic evidence only: it never requests, resets, or infers authorization.
struct MacPermissionObservationV1: Codable, Equatable {
    let contract: String
    let bundleIdentifier: String?
    let executablePath: String?
    let buildGitCommit: String?
    let buildGitDirty: Bool?
    let signingMode: String
    let processContext: String
    let permissionValuesAuthoritative: Bool
    let screenRecording: Bool
    let accessibility: Bool
}

/// Hidden headless route for diagnosing the installed app's current Apple preflight values.
/// Argument parsing is exact so malformed requests cannot fall through into the GUI lifecycle.
enum MacPermissionObserverCommand {
    static let flag = "--superconnect-permission-observe-v1"
    static let contract = "superconnect.mac-permission-observation-v1"

    static func parse(arguments: [String]) -> MacPermissionObserverRequest {
        let userArguments = Array(arguments.dropFirst())
        let containsObserverPrefix = userArguments.contains { $0.hasPrefix(flag) }
        guard containsObserverPrefix else { return .notRequested }
        guard userArguments == [flag] else { return .invalid }
        return .observe
    }

    static func runIfRequested(
        arguments: [String] = CommandLine.arguments,
        status: () -> (screenRecording: Bool, accessibility: Bool) = {
            SystemPermissions.hostStatus()
        },
        infoDictionary: [String: Any]? = Bundle.main.infoDictionary,
        bundleIdentifier: String? = Bundle.main.bundleIdentifier,
        executablePath: String? = Bundle.main.executableURL?.resolvingSymlinksInPath().path,
        permissionAuthority: () -> Bool = { getppid() == 1 },
        write: (Data) throws -> Void = { data in
            try FileHandle.standardOutput.write(contentsOf: data)
        }
    ) -> Int32? {
        switch parse(arguments: arguments) {
        case .notRequested:
            return nil
        case .invalid:
            return 64 // EX_USAGE
        case .observe:
            // A binary executed directly by Terminal is attributed to its responsible parent by TCC.
            // Never relabel that parent's grant as the app's permission. The direct CLI route remains
            // useful for identity diagnostics but its permission values fail closed.
            let authoritative = permissionAuthority()
            let observed = authoritative ? status() : (screenRecording: false, accessibility: false)
            let report = MacPermissionObservationV1(
                contract: contract,
                bundleIdentifier: bundleIdentifier,
                executablePath: executablePath,
                buildGitCommit: infoDictionary?["SuperconnectBuildGitCommit"] as? String,
                buildGitDirty: infoDictionary?["SuperconnectBuildGitDirty"] as? Bool,
                signingMode: AppSigningMode(
                    metadataValue: infoDictionary?["SuperconnectSigningMode"]
                ).rawValue,
                processContext: authoritative ? "launch-services-app" : "unverified-parent-process",
                permissionValuesAuthoritative: authoritative,
                screenRecording: observed.screenRecording,
                accessibility: observed.accessibility
            )
            do {
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
                var payload = try encoder.encode(report)
                payload.append(0x0A)
                try write(payload)
                return 0
            } catch {
                return 74 // EX_IOERR
            }
        }
    }
}
