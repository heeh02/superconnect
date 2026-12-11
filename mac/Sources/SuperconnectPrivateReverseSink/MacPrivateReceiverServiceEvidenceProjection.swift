import SuperconnectCore

/// Copies Rust-owned presentation state alongside independently observed connection/media evidence.
enum MacPrivateReceiverServiceEvidenceProjection {
    static func make(
        snapshot: MacPrivateReceiverPresentationSnapshot,
        detail: String? = nil,
        context: MacPrivateSessionControlWireContext?,
        media: MacPrivateReceiverMediaOwnerSnapshot?,
        progress: PortableReceiverProgressSnapshot?
    ) -> MacPrivateReceiverDashboardPresentation {
        .init(
            snapshot: snapshot,
            detail: detail,
            connection: .init(
                transport: context == nil ? nil : "TCP",
                sessionGeneration: context?.sessionGeneration.rawValue,
                streamEpoch: streamEpoch(media?.stream)
            ),
            progress: progressPresentation(progress)
        )
    }
}

private extension MacPrivateReceiverServiceEvidenceProjection {
    static func progressPresentation(
        _ snapshot: PortableReceiverProgressSnapshot?
    ) -> MacPrivateReceiverProgressPresentation {
        guard let snapshot else { return .init() }
        return .init(
            receiverComplete: .observed(snapshot.stages.receiverComplete.count),
            decoderSubmitted: .observed(snapshot.stages.decoderSubmit.count),
            decoderOutput: .observed(snapshot.stages.decoderOutput.count),
            renderCalled: .observed(snapshot.stages.renderCalled.count),
            presented: snapshot.stages.presented.count == 0
                ? .unavailable : .observed(snapshot.stages.presented.count)
        )
    }

    static func streamEpoch(_ stream: MacPrivateReceiverStreamScope?) -> UInt64? {
        switch stream {
        case nil: nil
        case .legacySession: 0
        case .epoch(let value): value
        }
    }
}
