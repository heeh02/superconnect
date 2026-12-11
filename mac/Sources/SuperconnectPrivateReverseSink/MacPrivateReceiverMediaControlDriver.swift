import Foundation

/// Owner-scoped post-ready media CONTROL seam. It publishes typed values only and deliberately owns
/// no socket, Session reducer, decoder, view, access-unit queue, clock or UI object.
public final class MacPrivateReceiverMediaControlDriver: @unchecked Sendable {
    public let context: MacPrivateSessionControlWireContext

    private enum State {
        case active
        case failed(MacPrivateReceiverMediaControlFailure)
        case released
    }

    private let lock = NSLock()
    private var state = State.active

    public init(context: MacPrivateSessionControlWireContext) {
        self.context = context
    }

    public func receive(
        _ frame: MacReceiverWireFrame
    ) -> Result<
        MacPrivateReceiverTaggedMediaControlEvent,
        MacPrivateReceiverMediaControlFailure
    > {
        lock.lock()
        defer { lock.unlock() }
        if let failure = terminalFailure() { return .failure(failure) }
        guard case .control(let flags, let payload) = frame else {
            return fail(.nonControlFrame)
        }
        guard flags == 0 else { return fail(.invalidControlFlags) }
        do {
            return .success(.init(
                context: context,
                event: try MacPrivateReceiverMediaControlCodec.decode(payload)
            ))
        } catch let reason as MacPrivateReceiverMediaControlFailureReason {
            return fail(reason)
        } catch {
            return fail(.invalidJSON)
        }
    }

    public func release() {
        lock.lock()
        state = .released
        lock.unlock()
    }

    private func terminalFailure() -> MacPrivateReceiverMediaControlFailure? {
        switch state {
        case .active: nil
        case .failed(let failure): failure
        case .released: .init(context: context, reason: .released)
        }
    }

    private func fail(
        _ reason: MacPrivateReceiverMediaControlFailureReason
    ) -> Result<
        MacPrivateReceiverTaggedMediaControlEvent,
        MacPrivateReceiverMediaControlFailure
    > {
        let failure = MacPrivateReceiverMediaControlFailure(context: context, reason: reason)
        state = .failed(failure)
        return .failure(failure)
    }
}

/// Pure classifier intended for a future owner-scoped CONTROL router after Session reaches Ready.
/// A recognized or malformed media message never enters the `.other` Session/control branch.
public final class MacPrivateReceiverPostReadyControlClassifier {
    private let media: MacPrivateReceiverMediaControlDriver

    public init(media: MacPrivateReceiverMediaControlDriver) {
        self.media = media
    }

    public func classify(
        _ frame: MacReceiverWireFrame
    ) -> MacPrivateReceiverPostReadyControlClassification {
        guard case .control(_, let payload) = frame else {
            return .media(media.receive(frame))
        }
        do {
            guard try MacPrivateReceiverMediaControlCodec.inspectKind(payload) != nil else {
                return .other(.init(context: media.context, frame: frame))
            }
            return .media(media.receive(frame))
        } catch {
            return .media(media.receive(frame))
        }
    }
}
