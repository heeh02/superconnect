import Foundation
#if SC_STANDARD_GUI_COMPOSITION
import SuperconnectCoreFFI
#endif

enum MacCoreABIObserverRequest: Equatable {
    case notRequested
    case invalid
    case write(outputPath: String)
}

/// Hidden, headless release-evidence route. Parsing is intentionally exact so a malformed probe
/// request can never fall through into the GUI lifecycle and accidentally touch AppKit, Keychain,
/// TCC, networking, or the product composition markers.
enum MacCoreABIObserverCommand {
    static let flag = "--superconnect-core-abi-observe-v1"

    static func parse(arguments: [String]) -> MacCoreABIObserverRequest {
        let userArguments = Array(arguments.dropFirst())
        let containsObserverPrefix = userArguments.contains { $0.hasPrefix(flag) }
        guard containsObserverPrefix else {
            return .notRequested
        }
        guard userArguments.count == 2,
              userArguments[0] == flag,
              !userArguments[1].isEmpty,
              !userArguments[1].contains("\0"),
              !userArguments[1].hasPrefix(flag) else {
            return .invalid
        }
        return .write(outputPath: userArguments[1])
    }

    static func runIfRequested(arguments: [String] = CommandLine.arguments) -> Int32? {
        switch parse(arguments: arguments) {
        case .notRequested:
            return nil
        case .invalid:
            return 64 // EX_USAGE
        case let .write(outputPath):
            #if SC_STANDARD_GUI_COMPOSITION
            let result = outputPath.withCString(sc_mac_core_abi_observer_write_file_v1)
            return result == 0 ? 0 : 74 // EX_IOERR
            #else
            // The compatibility graph is local migration support, never release-behavior proof.
            return 69 // EX_UNAVAILABLE
            #endif
        }
    }
}
