import Foundation

/// Per-engine FIFO authority for capture-resource transactions. A transaction keeps the barrier
/// until its explicit `done`, so a second caps update or recovery generation cannot reach a virtual
/// display while an older producer is still stopping or its graph replacement is still active.
final class HostResourceDrainBarrier: @unchecked Sendable {
    private struct Work {
        let id: UInt64
        let dispatch: (@escaping () -> Void) -> Void
        let operation: (@escaping () -> Void) -> Void
    }

    private let stateQ = DispatchQueue(label: "superconnect.host.resource-drain-barrier")
    private var nextID: UInt64 = 0
    private var active: Work?
    private var queue: [Work] = []
    private var drainWaiters: [((@escaping () -> Void) -> Void, () -> Void)] = []

    func enqueue(
        dispatch: @escaping (@escaping () -> Void) -> Void,
        operation: @escaping (@escaping () -> Void) -> Void
    ) {
        stateQ.async {
            self.nextID &+= 1
            if self.nextID == 0 { self.nextID = 1 }
            self.queue.append(Work(id: self.nextID, dispatch: dispatch, operation: operation))
            self.startNextIfNeeded()
        }
    }

    func whenDrained(
        dispatch: @escaping (@escaping () -> Void) -> Void,
        completion: @escaping () -> Void
    ) {
        stateQ.async {
            guard self.active != nil || !self.queue.isEmpty else {
                dispatch(completion)
                return
            }
            self.drainWaiters.append((dispatch, completion))
        }
    }

    private func startNextIfNeeded() {
        guard active == nil, !queue.isEmpty else { return }
        let work = queue.removeFirst()
        active = work
        work.dispatch { [weak self] in
            work.operation { self?.finish(work.id) }
        }
    }

    private func finish(_ id: UInt64) {
        stateQ.async {
            guard self.active?.id == id else { return }
            self.active = nil
            self.startNextIfNeeded()
            guard self.active == nil, self.queue.isEmpty else { return }
            let waiters = self.drainWaiters
            self.drainWaiters.removeAll()
            waiters.forEach { dispatch, completion in dispatch(completion) }
        }
    }
}

/// A terminal graph mutation may not release a virtual display until its capture producer has
/// actually stopped. This seam deliberately has no timeout: app shutdown remains deadline-bounded,
/// while the retained engine/display continue draining instead of becoming a use-after-destroy.
enum HostResourceDrain {
    static func perform(
        stop: @escaping (@escaping () -> Void) -> Void,
        afterStop: @escaping () -> Void = {},
        completionQueue: DispatchQueue,
        completion: @escaping () -> Void
    ) {
        DispatchQueue.global().async {
            let stopped = DispatchSemaphore(value: 0)
            stop { stopped.signal() }
            stopped.wait()
            afterStop()
            completionQueue.async(execute: completion)
        }
    }
}
