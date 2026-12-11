import Foundation

protocol RetryClock: Sendable {
    func sleep(for seconds: TimeInterval) async
}

struct SystemRetryClock: RetryClock {
    func sleep(for seconds: TimeInterval) async {
        let nanoseconds = UInt64(max(0, seconds) * 1_000_000_000)
        try? await Task.sleep(nanoseconds: nanoseconds)
    }
}
