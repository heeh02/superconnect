import Foundation

/// Thin owner/generation fence around the pure codec. Failure poisons only this instance; the caller
/// may use the tagged failure to close exactly that transport owner in a later integration slice.
public final class MacPrivateSessionControlWireDriver: @unchecked Sendable {
    public let context: MacPrivateSessionControlWireContext

    private enum State {
        case active
        case failed(MacPrivateSessionControlWireFailure)
        case released
    }

    private let lock = NSLock()
    private var state: State = .active

    public init(context: MacPrivateSessionControlWireContext) {
        self.context = context
    }

    public func receive(
        _ frame: MacReceiverWireFrame
    ) -> Result<MacPrivateSessionTaggedEvent, MacPrivateSessionControlWireFailure> {
        lock.lock()
        defer { lock.unlock() }
        if let terminal = terminalFailure() { return .failure(terminal) }
        guard case .control(let flags, let payload) = frame else {
            return fail(.nonControlFrame)
        }
        guard flags == 0 else { return fail(.invalidControlFlags) }
        do {
            return .success(.init(
                context: context,
                event: try MacPrivateSessionControlWireCodec.decode(payload)
            ))
        } catch let reason as MacPrivateSessionControlWireFailureReason {
            return fail(reason)
        } catch {
            return fail(.invalidJSON)
        }
    }

    public func encode(
        _ command: MacPrivateResponderSessionOutboundControl
    ) -> Result<MacPrivateSessionOutboundControl, MacPrivateSessionControlWireFailure> {
        lock.lock()
        defer { lock.unlock() }
        if let terminal = terminalFailure() { return .failure(terminal) }
        do {
            let payload = try MacPrivateSessionControlWireCodec.encode(
                command,
                expectedSessionGeneration: context.sessionGeneration
            )
            return .success(.init(context: context, payload: payload))
        } catch let reason as MacPrivateSessionControlWireFailureReason {
            return fail(reason)
        } catch {
            return fail(.invalidValue)
        }
    }

    public func release() {
        lock.lock()
        state = .released
        lock.unlock()
    }

    private func terminalFailure() -> MacPrivateSessionControlWireFailure? {
        switch state {
        case .active: nil
        case .failed(let failure): failure
        case .released: .init(context: context, reason: .released)
        }
    }

    private func fail<Value>(
        _ reason: MacPrivateSessionControlWireFailureReason
    ) -> Result<Value, MacPrivateSessionControlWireFailure> {
        let failure = MacPrivateSessionControlWireFailure(context: context, reason: reason)
        state = .failed(failure)
        return .failure(failure)
    }
}
