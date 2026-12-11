import Foundation

/// Pure bundle-metadata projection used by the AppKit window.
enum AppWindowTitle {
    static func resolve(infoDictionary: [String: Any]?) -> String {
        for key in ["CFBundleDisplayName", "CFBundleName"] {
            if let value = infoDictionary?[key] as? String {
                let title = value.trimmingCharacters(in: .whitespacesAndNewlines)
                if !title.isEmpty { return title }
            }
        }
        return "Superconnect"
    }
}
