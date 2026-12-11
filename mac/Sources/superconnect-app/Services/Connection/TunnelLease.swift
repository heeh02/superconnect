import Foundation

/// Thread-safe ownership for resources produced by asynchronous tunnel opens. A generation change
/// makes every older completion stale, so close/reopen races cannot reinstall superseded forwards.
final class TunnelLease<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var generation = 0
    private var value: Value?

    func beginOpen() -> (generation: Int, replaced: Value?) {
        locked {
            generation &+= 1
            let replaced = value
            value = nil
            return (generation, replaced)
        }
    }

    func install(_ candidate: Value, generation expected: Int) -> Bool {
        locked {
            guard generation == expected else { return false }
            value = candidate
            return true
        }
    }

    func invalidate() -> Value? {
        locked {
            generation &+= 1
            let invalidated = value
            value = nil
            return invalidated
        }
    }

    private func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }
}

enum TunnelRetrySchedule {
    private static let delays: [TimeInterval] = [1.5, 3, 6, 10]

    static func delay(attempt: Int) -> TimeInterval {
        delays[min(max(0, attempt), delays.count - 1)]
    }
}
