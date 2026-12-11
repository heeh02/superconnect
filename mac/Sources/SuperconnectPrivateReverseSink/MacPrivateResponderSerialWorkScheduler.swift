import Foundation

/// Owner-local executor for responder authentication effects.
///
/// Every instance owns a private serial queue. Scheduled work is owned by Dispatch, not by this
/// wrapper, so releasing the scheduler neither cancels pending work nor synchronously drains it.
public final class MacPrivateResponderSerialWorkScheduler:
    MacPrivateResponderWorkScheduling {
    private let queue: DispatchQueue

    public init(context: MacPrivateSessionControlWireContext) {
        queue = DispatchQueue(
            label: "superconnect.private.responder.auth.\(context.owner.rawValue).\(context.sessionGeneration.rawValue)",
            qos: .userInitiated,
            autoreleaseFrequency: .workItem
        )
    }

    public func schedule(_ work: @escaping () -> Void) {
        queue.async(execute: DispatchWorkItem(block: work))
    }
}
