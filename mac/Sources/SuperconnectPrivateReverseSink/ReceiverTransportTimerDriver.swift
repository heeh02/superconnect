import Foundation
import SuperconnectCore

enum ReceiverTransportTimerKey: Hashable {
    case listener(route: MacReceiverTransportRoute, token: PortableListenerTimerToken)
    case admission(owner: MacReceiverTransportOwnerID, token: PortableAdmissionTimerToken)
}

protocol ReceiverTransportTimerDriving: AnyObject {
    func arm(key: ReceiverTransportTimerKey, delayMs: UInt64, fired: @escaping () -> Void)
    func cancel(key: ReceiverTransportTimerKey)
    func cancelAll()
}

final class DispatchReceiverTransportTimerDriver: ReceiverTransportTimerDriving {
    private let queue: DispatchQueue
    private var timers: [ReceiverTransportTimerKey: DispatchSourceTimer] = [:]

    init(queue: DispatchQueue) {
        self.queue = queue
    }

    func arm(key: ReceiverTransportTimerKey, delayMs: UInt64, fired: @escaping () -> Void) {
        dispatchPrecondition(condition: .onQueue(queue))
        precondition(timers[key] == nil, "portable core armed a duplicate receiver timer")
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + .milliseconds(Int(delayMs)))
        timer.setEventHandler { [weak self, weak timer] in
            guard let self, let timer, self.timers[key] === timer else { return }
            self.timers.removeValue(forKey: key)
            timer.cancel()
            fired()
        }
        timers[key] = timer
        timer.resume()
    }

    func cancel(key: ReceiverTransportTimerKey) {
        dispatchPrecondition(condition: .onQueue(queue))
        guard let timer = timers.removeValue(forKey: key) else { return }
        timer.setEventHandler {}
        timer.cancel()
    }

    func cancelAll() {
        dispatchPrecondition(condition: .onQueue(queue))
        let current = Array(timers.values)
        timers.removeAll()
        for timer in current {
            timer.setEventHandler {}
            timer.cancel()
        }
    }
}
