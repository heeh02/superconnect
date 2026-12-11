import Foundation

/// Owns the transient SwiftUI input bytes. It is a UI-side buffer only; activation requests must
/// synchronously encode a strict wire body before entering an async task and must not capture the
/// source `String` in that task.
public final class MacCommercialSensitiveTextBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var bytes: [UInt8] = []

    public init() {}

    deinit { clear() }

    public var isEmpty: Bool {
        lock.lock()
        defer { lock.unlock() }
        return bytes.isEmpty
    }

    public func replace(_ value: String) {
        lock.lock()
        wipeLocked()
        bytes = Array(value.utf8)
        lock.unlock()
    }

    @discardableResult
    public func withValue<T>(_ body: (String) throws -> T) rethrows -> T? {
        lock.lock()
        guard !bytes.isEmpty else {
            lock.unlock()
            return nil
        }
        let value = String(decoding: bytes, as: UTF8.self)
        defer {
            wipeLocked()
            lock.unlock()
        }
        return try body(value)
    }

    public func clear() {
        lock.lock()
        wipeLocked()
        lock.unlock()
    }

    private func wipeLocked() {
        for index in bytes.indices { bytes[index] = 0 }
        bytes.removeAll(keepingCapacity: false)
    }
}

/// Owns an encoded request body for the lifetime of one activation operation. The body is mutable
/// so cancellation and transport completion can make a best-effort overwrite, while the task
/// carries only this small owner and never an email or verification-code `String`.
public final class MacCommercialSensitiveDataOwner: @unchecked Sendable {
    private let lock = NSLock()
    private var bytes: [UInt8]

    public init(_ data: Data) {
        bytes = Array(data)
    }

    deinit { clear() }

    public var isEmpty: Bool {
        lock.lock()
        defer { lock.unlock() }
        return bytes.isEmpty
    }

    public func snapshot() -> Data {
        lock.lock()
        defer { lock.unlock() }
        return Data(bytes)
    }

    public func clear() {
        lock.lock()
        for index in bytes.indices { bytes[index] = 0 }
        bytes.removeAll(keepingCapacity: false)
        lock.unlock()
    }
}
