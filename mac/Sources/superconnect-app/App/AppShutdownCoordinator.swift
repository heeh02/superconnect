import Foundation

/// One best-effort cleanup atom. The coordinator runs atoms concurrently so a slow bridge or
/// tunnel cannot prevent unrelated receiver/source resources from being released before deadline.
struct AppShutdownWork: @unchecked Sendable {
    let label: String
    private let operation: () -> Void

    init(label: String, operation: @escaping () -> Void) {
        self.label = label
        self.operation = operation
    }

    func perform() { operation() }
}

enum AppShutdownStartResult: Equatable {
    case started
    case alreadyRunning
    case alreadyFinished
}

/// Makes application termination terminal, idempotent and bounded.
///
/// The caller performs only cheap detachment in `stopImmediate` / `takeDeferredWork`. Potentially
/// blocking engine, receiver and bridge cleanup is moved to the concurrent worker queue. Completion
/// fires when every atom finishes or when the one total deadline expires, whichever happens first.
final class AppShutdownCoordinator: @unchecked Sendable {
    private enum State { case idle, running, finished }

    private let lock = NSLock()
    private let totalDeadline: TimeInterval
    private let workerQueue: DispatchQueue
    private let completionQueue: DispatchQueue
    private var state: State = .idle

    init(
        totalDeadline: TimeInterval,
        workerQueue: DispatchQueue = DispatchQueue(
            label: "superconnect.app-shutdown.work",
            qos: .userInitiated,
            attributes: .concurrent
        ),
        completionQueue: DispatchQueue = DispatchQueue(
            label: "superconnect.app-shutdown.completion",
            qos: .userInitiated
        )
    ) {
        self.totalDeadline = max(0, totalDeadline)
        self.workerQueue = workerQueue
        self.completionQueue = completionQueue
    }

    @discardableResult
    @MainActor
    func begin(
        stopImmediate: @MainActor () -> Void,
        takeDeferredWork: @MainActor () -> [AppShutdownWork],
        completion: @escaping () -> Void
    ) -> AppShutdownStartResult {
        lock.lock()
        switch state {
        case .idle:
            state = .running
            lock.unlock()
        case .running:
            lock.unlock()
            return .alreadyRunning
        case .finished:
            lock.unlock()
            return .alreadyFinished
        }

        let deadline = DispatchTime.now() + totalDeadline
        stopImmediate()
        let work = takeDeferredWork()
        let group = DispatchGroup()

        for item in work {
            group.enter()
            workerQueue.async {
                item.perform()
                group.leave()
            }
        }

        group.notify(queue: completionQueue) { [weak self] in
            self?.finish(completion)
        }
        completionQueue.asyncAfter(deadline: deadline) { [weak self] in
            self?.finish(completion)
        }
        return .started
    }

    private func finish(_ completion: () -> Void) {
        lock.lock()
        guard state == .running else {
            lock.unlock()
            return
        }
        state = .finished
        lock.unlock()
        completion()
    }
}
