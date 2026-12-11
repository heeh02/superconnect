import Foundation

extension MacPrivateReceiverService {
    func apply(
        _ outcome: MacPrivateReceiverMediaOwnerOutcome,
        to context: MacPrivateSessionControlWireContext
    ) {
        guard var record = exactRecord(context) else { return }
        switch outcome {
        case .configured(let configuration, _):
            applyDisplayed(.mediaConfigured(
                generation: context.sessionGeneration.rawValue,
                width: UInt32(configuration.width),
                height: UInt32(configuration.height)
            ), context: context)
        case .recoveryAnchorArmed:
            applyDisplayed(.mediaRecoveryStarted(
                generation: context.sessionGeneration.rawValue,
                reason: .decoderBacklog
            ), context: context)
        case .frameSubmitted(_, _, let anchor):
            if anchor { record.recovery.anchorAccepted() }
            // This is the first point where strict wire validation, the exact media owner, and the
            // concrete decoder runtime all agree that an AU was accepted.
            if !record.streamingStarted {
                record.streamingStarted = true
                connection.streamingStarted(context: context)
            }
        case .videoEpochRecorded:
            break
        case .rejected(let reason):
            switch reason {
            case .anchorRequired:
                applyDisplayed(.mediaAwaitingAnchor(
                    generation: context.sessionGeneration.rawValue,
                    reason: .decoderInputFailure
                ), context: context)
            case .decoderRejected(let result):
                let isAlreadyHandled = record.recovery.isRecovering
                    && result.decoderGeneration
                        != record.media.snapshot().decoderGeneration?.rawValue
                if isAlreadyHandled {
                    // A synchronous VT input failure can publish fatal progress before submit()
                    // returns. If that callback already rebuilt the decoder, this old result is the
                    // same failure, not a second recovery failure.
                    records[context.owner] = record
                    return
                }
                records[context.owner] = record
                handleRecoverableFailure(context)
                return
            case .runtimeOperationFailed:
                records[context.owner] = record
                handleRecoverableFailure(context)
                return
            case .recoveryAnchorMismatch, .unauthorizedStreamTransition:
                record.recovery.failClosed()
                records[context.owner] = record
                markFailedAndRelease(context)
                return
            default:
                record.recovery.failClosed()
                records[context.owner] = record
                markFailedAndRelease(context)
                return
            }
        }
        records[context.owner] = record
    }

    /// Recovery is owner-scoped and intentionally independent from the dashboard's displayed owner.
    func handleRecoverableFailure(_ context: MacPrivateSessionControlWireContext) {
        guard var record = exactRecord(context), !record.releaseRequested else { return }
        let effect = record.recovery.recoverableFailure()
        records[context.owner] = record
        switch effect {
        case .none:
            break
        case .release:
            markFailedAndRelease(context)
        case .resetAndRequest:
            startReliableRecovery(context)
        }
    }

    func keyframeRequestCompleted(
        context: MacPrivateSessionControlWireContext,
        result: MacPrivateReceiverConnectionCommandResult
    ) {
        guard var record = exactRecord(context), !record.releaseRequested else { return }
        let effect = record.recovery.requestCompleted(result)
        records[context.owner] = record
        if effect == .release {
            markFailedAndRelease(context)
        } else if record.recovery.phase == .awaitingAnchor {
            applyDisplayed(.mediaAwaitingAnchor(
                generation: context.sessionGeneration.rawValue,
                reason: .decoderInputFailure
            ), context: context)
        }
        publishPresentation(force: false)
    }
}

private extension VideoDecoderSubmitResult {
    var decoderGeneration: UInt64 {
        switch self {
        case .accepted(let identity), .awaitingAnchor(let identity), .fatal(let identity),
             .invalid(let identity, _), .inputFailure(let identity, _, _),
             .staleGeneration(let identity, _):
            identity.generation
        }
    }
}

private extension MacPrivateReceiverService {
    func startReliableRecovery(_ context: MacPrivateSessionControlWireContext) {
        guard var record = exactRecord(context), !record.releaseRequested else { return }
        switch record.media.beginReliableRecovery() {
        case .armed:
            applyDisplayed(.mediaRecoveryStarted(
                generation: context.sessionGeneration.rawValue,
                reason: .decoderInputFailure
            ), context: context)
            connection.requestKeyframe(context: context) { [bridge] result in
                bridge.keyframeRequestCompleted(context: context, result: result)
            }
        case .rejected:
            record.recovery.failClosed()
            records[context.owner] = record
            markFailedAndRelease(context)
        }
    }
}
