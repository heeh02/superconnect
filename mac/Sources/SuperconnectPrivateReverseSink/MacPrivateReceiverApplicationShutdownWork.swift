import Foundation

/// A one-shot receiver transport stop prepared on the main actor and performed by the app's
/// bounded background shutdown coordinator. The operation itself only talks to queue-owning
/// transport code; no AppKit or observable UI state crosses the actor boundary.
public struct MacPrivateReceiverApplicationShutdownWork: @unchecked Sendable {
    private let operation: () -> Void

    init(operation: @escaping () -> Void) {
        self.operation = operation
    }

    public func perform() { operation() }
}
