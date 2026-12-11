import Combine
import Foundation

enum DisplayGraphMutationKind: Equatable, Sendable {
    case create
    case reconfigure
    case destroy
}

enum DisplayGraphGrantResult: Equatable {
    case granted
    case alreadyGranted
    case retainedTopology
    case stale
}

/// One process-global virtual-display mutation. The request is emitted in FIFO order and cannot run
/// until the connection coordinator has restored any primary-display lease and proven EXTEND on wire.
final class DisplayGraphMutationRequest: @unchecked Sendable {
    let id: UInt64
    let participantID: UUID
    let kind: DisplayGraphMutationKind

    private let dispatch: (@escaping () -> Void) -> Void
    private let operation: (@escaping () -> Void) -> Void
    private let participantCompleted: (() -> Void)?
    private let authorize: (UInt64) -> DisplayGraphGrantResult
    private let finished: (UInt64, @escaping (Bool) -> Void) -> Void
    private let lock = NSLock()
    private var granted = false

    init(
        id: UInt64,
        participantID: UUID,
        kind: DisplayGraphMutationKind,
        dispatch: @escaping (@escaping () -> Void) -> Void,
        operation: @escaping (@escaping () -> Void) -> Void,
        participantCompleted: (() -> Void)?,
        authorize: @escaping (UInt64) -> DisplayGraphGrantResult,
        finished: @escaping (UInt64, @escaping (Bool) -> Void) -> Void
    ) {
        self.id = id
        self.participantID = participantID
        self.kind = kind
        self.dispatch = dispatch
        self.operation = operation
        self.participantCompleted = participantCompleted
        self.authorize = authorize
        self.finished = finished
    }

    /// `completion` runs on the main queue before the next queued mutation is published. Its Boolean
    /// is true only when this completion drained the process-global queue, so policy may request a
    /// fresh PRIMARY session without racing a mutation that was already waiting.
    @discardableResult
    func grant(completion: @escaping (Bool) -> Void) -> DisplayGraphGrantResult {
        lock.lock()
        guard !granted else { lock.unlock(); return .alreadyGranted }
        let authorization = authorize(id)
        guard authorization == .granted else { lock.unlock(); return authorization }
        granted = true
        lock.unlock()
        dispatch { [operation, finished, id] in
            operation {
                finished(id, completion)
            }
        }
        return .granted
    }

    func notifyParticipantCompleted() {
        guard let participantCompleted else { return }
        dispatch(participantCompleted)
    }
}

/// Serializes every app-owned `VirtualDisplay` create/destroy/reconfigure across all connections.
/// It deliberately does not decide topology policy; requests are granted only by the device-bound
/// connection coordinator after the current primary holder has been safely downgraded.
final class DisplayGraphMutationCoordinator: @unchecked Sendable {
    final class Participant: @unchecked Sendable {
        let id = UUID()
        private let owner: DisplayGraphMutationCoordinator
        private let dispatch: (@escaping () -> Void) -> Void

        init(
            owner: DisplayGraphMutationCoordinator,
            dispatch: @escaping (@escaping () -> Void) -> Void
        ) {
            self.owner = owner
            self.dispatch = dispatch
        }

        func request(
            _ kind: DisplayGraphMutationKind,
            operation: @escaping (@escaping () -> Void) -> Void,
            completion: (() -> Void)? = nil
        ) {
            owner.enqueue(
                participantID: id, kind: kind, dispatch: dispatch, operation: operation,
                completion: completion
            )
        }

        func requestSync(_ kind: DisplayGraphMutationKind, operation: @escaping () -> Void) {
            request(kind) { done in operation(); done() }
        }

        /// Drops requests that have not been granted. An active request retains its execution
        /// authority until its explicit completion, so a disappearing connection cannot overlap it.
        func close() { owner.closeParticipant(participantID: id) }

        /// Runs only after this participant has no active or queued graph authority. Terminal
        /// teardown uses this to distinguish a real topology-restore failure from a stale queued
        /// create that merely still has to drain.
        func whenDrained(_ completion: @escaping () -> Void) {
            owner.whenDrained(participantID: id, dispatch: dispatch, completion: completion)
        }

        var hasPendingMutation: Bool { owner.hasPendingMutation(participantID: id) }
    }

    private let subject = PassthroughSubject<DisplayGraphMutationRequest, Never>()
    var publisher: AnyPublisher<DisplayGraphMutationRequest, Never> {
        subject.receive(on: RunLoop.main).eraseToAnyPublisher()
    }
    private let lock = NSLock()
    private let hasRetainedPrimaryTopology: () -> Bool
    private var nextID: UInt64 = 0
    private var epoch: UInt64 = 0
    private var active: DisplayGraphMutationRequest?
    private var queue: [DisplayGraphMutationRequest] = []
    private var closedParticipants: Set<UUID> = []
    private var drainWaiters: [UUID: [() -> Void]] = [:]

    init(hasRetainedPrimaryTopology: @escaping () -> Bool = { false }) {
        self.hasRetainedPrimaryTopology = hasRetainedPrimaryTopology
    }

    var currentEpoch: UInt64 {
        lock.lock(); defer { lock.unlock() }
        return epoch
    }

    var hasRetainedTopologyAuthority: Bool {
        lock.lock(); defer { lock.unlock() }
        return hasRetainedPrimaryTopology()
    }

    /// Executes a topology operation under the same lock that admits graph mutations. The expected
    /// epoch binds a session commit to the exact graph it negotiated; enqueue/finish both invalidate it.
    func withQuiescentGraph(
        expectedEpoch: UInt64,
        _ operation: () -> Void
    ) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard active == nil, queue.isEmpty, epoch == expectedEpoch,
              !hasRetainedPrimaryTopology() else { return false }
        operation()
        return true
    }

    func makeParticipant(
        dispatch: @escaping (@escaping () -> Void) -> Void
    ) -> Participant {
        Participant(owner: self, dispatch: dispatch)
    }

    private func enqueue(
        participantID: UUID,
        kind: DisplayGraphMutationKind,
        dispatch: @escaping (@escaping () -> Void) -> Void,
        operation: @escaping (@escaping () -> Void) -> Void,
        completion: (() -> Void)?
    ) {
        lock.lock()
        guard !closedParticipants.contains(participantID) else {
            lock.unlock()
            if let completion { dispatch(completion) }
            return
        }
        epoch &+= 1
        nextID &+= 1
        if nextID == 0 { nextID = 1 }
        let request = DisplayGraphMutationRequest(
            id: nextID, participantID: participantID, kind: kind,
            dispatch: dispatch, operation: operation,
            participantCompleted: completion,
            authorize: { [weak self] id in self?.authorize(id) ?? .stale },
            finished: { [weak self] id, beforeNext in
                self?.finish(id, beforeNext: beforeNext)
            }
        )
        queue.append(request)
        let publish = activateNextLocked()
        lock.unlock()
        publishOnMain(publish)
    }

    private func finish(_ id: UInt64, beforeNext: @escaping (Bool) -> Void) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.lock.lock()
            guard self.active?.id == id else { self.lock.unlock(); return }
            let completed = self.active
            self.active = nil
            self.epoch &+= 1
            let publish = self.activateNextLocked()
            let drained = publish == nil
            let participantDrained = completed.map {
                self.takeDrainWaitersLocked(participantID: $0.participantID)
            } ?? []
            self.lock.unlock()

            // Clear the completed participant's policy state before exposing the next request.
            // If the queue is drained, this is also the only safe point to begin a fresh PRIMARY
            // negotiation; otherwise the next request stays the topology barrier.
            beforeNext(drained)
            if let publish { self.subject.send(publish) }
            completed?.notifyParticipantCompleted()
            participantDrained.forEach { $0() }
        }
    }

    private func authorize(_ id: UInt64) -> DisplayGraphGrantResult {
        lock.lock(); defer { lock.unlock() }
        guard active?.id == id else { return .stale }
        return hasRetainedPrimaryTopology() ? .retainedTopology : .granted
    }

    private func activateNextLocked() -> DisplayGraphMutationRequest? {
        guard active == nil, !queue.isEmpty else { return nil }
        let next = queue.removeFirst()
        active = next
        return next
    }

    private func hasPendingMutation(participantID: UUID) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return hasPendingMutationLocked(participantID: participantID)
    }

    private func closeParticipant(participantID: UUID) {
        lock.lock()
        closedParticipants.insert(participantID)
        let previousCount = queue.count
        queue.removeAll { $0.participantID == participantID }
        if queue.count != previousCount { epoch &+= 1 }
        let drained = takeDrainWaitersLocked(participantID: participantID)
        lock.unlock()
        drained.forEach { $0() }
    }

    private func whenDrained(
        participantID: UUID,
        dispatch: @escaping (@escaping () -> Void) -> Void,
        completion: @escaping () -> Void
    ) {
        lock.lock()
        if !hasPendingMutationLocked(participantID: participantID) {
            lock.unlock()
            dispatch(completion)
            return
        }
        drainWaiters[participantID, default: []].append { dispatch(completion) }
        lock.unlock()
    }

    private func hasPendingMutationLocked(participantID: UUID) -> Bool {
        active?.participantID == participantID
            || queue.contains(where: { $0.participantID == participantID })
    }

    private func takeDrainWaitersLocked(
        participantID: UUID
    ) -> [() -> Void] {
        guard !hasPendingMutationLocked(participantID: participantID) else { return [] }
        return drainWaiters.removeValue(forKey: participantID) ?? []
    }

    private func publishOnMain(_ request: DisplayGraphMutationRequest?) {
        guard let request else { return }
        DispatchQueue.main.async { [subject] in subject.send(request) }
    }
}
