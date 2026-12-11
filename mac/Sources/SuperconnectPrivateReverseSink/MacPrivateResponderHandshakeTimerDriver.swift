import Foundation

protocol MacPrivateResponderHandshakeTimerSource: AnyObject {
    func schedule(after: DispatchTimeInterval)
    func setEventHandler(_ handler: @escaping () -> Void)
    func activate()
    func cancel()
}

private final class DispatchResponderHandshakeTimerSource:
    MacPrivateResponderHandshakeTimerSource {
    private let source: DispatchSourceTimer

    init(queue: DispatchQueue) {
        source = DispatchSource.makeTimerSource(queue: queue)
    }

    func schedule(after interval: DispatchTimeInterval) {
        source.schedule(deadline: .now() + interval)
    }

    func setEventHandler(_ handler: @escaping () -> Void) {
        source.setEventHandler(handler: handler)
    }

    func activate() { source.activate() }
    func cancel() { source.cancel() }
}

/// One-shot handshake clock for exactly one transport owner and Session generation.
///
/// The Rust Session owns timeout policy and timer identity. This platform effect only schedules the
/// fixed wall-clock deadline, serializes source lifetime, and suppresses stale Dispatch callbacks.
public final class MacPrivateResponderHandshakeTimerDriver: MacPrivateResponderTimerDriving {
    private struct ActiveTimer {
        let context: MacPrivateResponderTimerContext
        let source: any MacPrivateResponderHandshakeTimerSource
    }

    private let ownerContext: MacPrivateSessionControlWireContext
    private let timeout: DispatchTimeInterval
    private let executor: DispatchQueue
    private let executorKey = DispatchSpecificKey<UInt8>()
    private let sourceFactory: (DispatchQueue) -> any MacPrivateResponderHandshakeTimerSource
    private var active: ActiveTimer?
    private var closed = false

    public convenience init(
        context: MacPrivateSessionControlWireContext,
        timeout: DispatchTimeInterval = .seconds(30)
    ) {
        let executor = DispatchQueue(label:
            "superconnect.private.responder.handshake.\(context.owner.rawValue)"
        )
        self.init(
            context: context,
            timeout: timeout,
            executor: executor,
            sourceFactory: { DispatchResponderHandshakeTimerSource(queue: $0) }
        )
    }

    init(
        context: MacPrivateSessionControlWireContext,
        timeout: DispatchTimeInterval,
        executor: DispatchQueue,
        sourceFactory: @escaping (
            DispatchQueue
        ) -> any MacPrivateResponderHandshakeTimerSource
    ) {
        ownerContext = context
        self.timeout = timeout
        self.executor = executor
        self.sourceFactory = sourceFactory
        executor.setSpecific(key: executorKey, value: 1)
    }

    deinit {
        onExecutor { shutdownOwned() }
    }

    public func arm(
        context: MacPrivateResponderTimerContext,
        fire: @escaping (MacPrivateResponderTimerContext) -> Void
    ) {
        onExecutor {
            guard !closed, active == nil,
                  context.generation == ownerContext.sessionGeneration else { return }
            let source = sourceFactory(executor)
            active = ActiveTimer(context: context, source: source)
            source.setEventHandler { [weak self, weak source] in
                guard let source else { return }
                self?.onExecutor {
                    self?.fireOwned(context: context, source: source, fire: fire)
                }
            }
            source.schedule(after: timeout)
            source.activate()
        }
    }

    public func cancel(context: MacPrivateResponderTimerContext) {
        onExecutor {
            guard context.generation == ownerContext.sessionGeneration,
                  let current = active,
                  current.context == context else { return }
            retireOwned(current)
        }
    }

    private func fireOwned(
        context: MacPrivateResponderTimerContext,
        source: any MacPrivateResponderHandshakeTimerSource,
        fire: (MacPrivateResponderTimerContext) -> Void
    ) {
        dispatchPrecondition(condition: .onQueue(executor))
        guard !closed, let current = active,
              current.context == context, current.source === source else { return }
        retireOwned(current)
        fire(context)
    }

    private func retireOwned(_ timer: ActiveTimer) {
        dispatchPrecondition(condition: .onQueue(executor))
        guard let current = active, current.source === timer.source else { return }
        active = nil
        timer.source.setEventHandler {}
        timer.source.cancel()
    }

    private func shutdownOwned() {
        dispatchPrecondition(condition: .onQueue(executor))
        guard !closed else { return }
        closed = true
        if let active { retireOwned(active) }
    }

    private func onExecutor<T>(_ body: () throws -> T) rethrows -> T {
        if DispatchQueue.getSpecific(key: executorKey) == 1 { return try body() }
        return try executor.sync(execute: body)
    }
}
