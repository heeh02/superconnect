import Foundation
import SuperconnectCore
import SuperconnectProducer

extension HostMediaRouter {
    func route(
        _ accessUnit: EncodedAccessUnit,
        from prod: Producer,
        context: HostMediaSessionContext,
        epoch: UInt64,
        metaVersion: UInt8,
        writer: ReliableVideoFrameWriter,
        optionalSender: OptionalVideoSender?
    ) {
        let allocation = mediaLedger.record(
            sourceFrameID: accessUnit.token.sourceFrameID,
            encodedBytes: accessUnit.data.count,
            encodedAt: accessUnit.encodeCompletedNs
        )
        let ticket: PortableMediaTicket?
        switch allocation {
        case .pending(let allocated): ticket = allocated
        case .compatibilityBypass: ticket = nil
        case .dropped(let reason):
            hooks?.diag("media ledger pre-route drop reason=\(reason)")
            return
        case .rejected:
            hooks?.diag("media ledger rejected encoded AU; route failed closed")
            return
        }
        let metadata = VideoFrameMeta.encode(VideoFrameMeta.Fields(
            isSynthetic: accessUnit.token.isSynthetic, isKeyframe: accessUnit.isKeyframe,
            sourceFrameID: UInt32(truncatingIfNeeded: accessUnit.token.sourceFrameID),
            captureTimeMs: accessUnit.token.captureTimeMs,
            accessUnitSeq: UInt32(truncatingIfNeeded: accessUnit.token.accessUnitSeq),
            streamEpoch: epoch), wireVersion: metaVersion)
        let (current, routeOptional, recovering) = observeRoute(accessUnit, from: prod)
        guard current else {
            if let ticket { _ = mediaLedger.settle(ticket, as: .dropped(.staleProducer)) }
            return
        }

        let sendReliable = { [weak self, weak prod] in
            guard let self else { return }
            self.reliableGate.write(accessUnit, metadata: metadata, writer: writer) { completion in
                if let ticket { _ = self.mediaLedger.settleReliable(ticket, completion: completion) }
                if completion == .current(.submitted), let prod,
                   self.isCurrentProducer(ObjectIdentifier(prod)) {
                    prod.kick()
                }
            }
        }

        if accessUnit.isKeyframe, optionalSender != nil, (routeOptional || recovering),
           claimRecoveryAnchor(from: prod) {
            let pending = PendingRecoveryAnchor(
                accessUnit: accessUnit, metadata: metadata, context: context,
                writer: writer, optionalSender: optionalSender!, producer: prod, ticket: ticket)
            lifeQ.async { [weak self] in self?.acceptRecoveryAnchor(pending, generation: epoch) }
        } else if !accessUnit.isKeyframe, let optionalSender, routeOptional {
            var plaintext = Data(capacity: metadata.count + accessUnit.data.count)
            plaintext.append(metadata)
            plaintext.append(accessUnit.data)
            guard let record = context.session.authenticatedPayload(
                channel: .video, payload: plaintext
            ) else {
                if let ticket { _ = mediaLedger.settle(ticket, as: .dropped(.policy)) }
                downgradeToReliable(reason: "SC-RECORD-v1 unavailable for optional video")
                return
            }
            optionalSender.sendOptional(frame: record, isKeyframe: false, prefix: Data())
            if let ticket { _ = mediaLedger.settle(ticket, as: .auxiliarySubmitted) }
        } else if recovering {
            if let ticket { _ = mediaLedger.settle(ticket, as: .dropped(.superseded)) }
        } else {
            sendReliable()
        }
        hooks?.connected()
    }
}
