import Foundation

enum HostConnectionDiagnostics {
    private static let queue = DispatchQueue(label: "superconnect.host.diag")
    private static let path = "/tmp/sc-mac-diag.log"

    static func write(_ message: String) {
        queue.async {
            if let attributes = try? FileManager.default.attributesOfItem(atPath: path),
               let size = attributes[.size] as? Int, size > 256 * 1024 {
                try? FileManager.default.removeItem(atPath: path)
            }
            if !FileManager.default.fileExists(atPath: path) {
                FileManager.default.createFile(atPath: path, contents: nil)
            }
            guard let handle = FileHandle(forWritingAtPath: path) else { return }
            handle.seekToEndOfFile()
            if let data = (message + "\n").data(using: .utf8) { handle.write(data) }
            try? handle.close()
        }
    }
}
