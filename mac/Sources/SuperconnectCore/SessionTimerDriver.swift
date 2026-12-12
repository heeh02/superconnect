import Foundation

protocol SessionTimerDriving: AnyObject {
    func arm(token: UInt64, fire: @escaping (UInt64) -> Void)
    func helloAcknowledged()
    func cancel(token: UInt64)
}

/// Rust owns one timer token from connection start through capability commit. Give the user
/// a full 75 seconds to confirm the first pairing, then shorten the remaining authentication
/// budget once the responder has returned its challenge.
final class DispatchSessionTimerDriver: SessionTimerDriving {
    static let openingSeconds = 10 + 75
    static let proofSeconds = 10
    private let queue = DispatchQueue(label: "superconnect.session.timer")
    private var current: (token: UInt64, timer: DispatchSourceTimer)?

    func arm(token: UInt64, fire: @escaping (UInt64) -> Void) {
        precondition(current == nil && token != 0)
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.setEventHandler { fire(token) }
        current = (token, timer)
        timer.schedule(deadline: .now() + .seconds(Self.openingSeconds))
        timer.resume()
    }

    func helloAcknowledged() {
        current?.timer.schedule(deadline: .now() + .seconds(Self.proofSeconds))
    }

    func cancel(token: UInt64) {
        guard current?.token == token else { return }
        current?.timer.cancel()
        current = nil
    }

    deinit { current?.timer.cancel() }
}
