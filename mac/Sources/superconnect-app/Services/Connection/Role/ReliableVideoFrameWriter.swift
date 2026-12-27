import Foundation
import SuperconnectCore
import SuperconnectProducer

/// Writes one encoded access unit as one reliable logical message. The terminal reports local
/// transport processing only. A retired Session cannot fall back to unprotected fixture framing.
struct ReliableVideoFrameWriter {
    private enum Destination {
        case session(() -> Session?)
        case fixture(Transport)
    }
    private let destination: Destination

    init(transport: Transport) {
        destination = .fixture(transport)
    }

    init(session: Session) {
        destination = .session({ [weak session] in session })
    }

    func write(
        _ accessUnit: EncodedAccessUnit,
        metadata: Data,
        recovery: ReliableVideoRecovery? = nil,
        onLocalTerminal: ((TransportLocalSendOutcome) -> Void)?
    ) {
        switch destination {
        case .session(let current):
            guard let session = current() else { onLocalTerminal?(.failed); return }
            var payload = Data(capacity: metadata.count + accessUnit.data.count)
            payload.append(metadata)
            payload.append(accessUnit.data)
            session.sendReliableVideo(
                payload, isKeyframe: accessUnit.isKeyframe, recovery: recovery,
                localCompletion: onLocalTerminal)
        case .fixture(let transport):
            var parts: [Data] = []
            if let recovery {
                guard accessUnit.isKeyframe, let prefix = recovery.controlPayloads() else {
                    onLocalTerminal?(.failed)
                    return
                }
                parts = prefix.map { FrameCodec.encode(channel: .control, payload: $0) }
            }
            parts.append(FrameCodec.encodeHeader(
                channel: Channel.video.rawValue,
                flags: accessUnit.isKeyframe ? FrameFlags.keyframe.rawValue : 0,
                payloadLength: metadata.count + accessUnit.data.count))
            parts.append(metadata)
            parts.append(accessUnit.data)
            transport.sendLogicalMessage(parts: parts, localCompletion: onLocalTerminal)
        }
    }
}
