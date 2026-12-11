import Foundation
import SuperconnectCore
import SuperconnectProducer

/// Writes one encoded access unit as one reliable logical message.
///
/// `onLocalTerminal` reports only the Transport's local send terminal. It is not a receiver
/// acknowledgement and must not be used as one.
struct ReliableVideoFrameWriter {
    let transport: Transport
    private let makeFrame: ((Channel, FrameFlags, Data) -> Data?)?

    init(transport: Transport) {
        self.transport = transport
        makeFrame = nil
    }

    init(session: Session, transport: Transport) {
        self.transport = transport
        makeFrame = { [weak session] channel, flags, payload in
            session?.framedPayload(channel: channel, flags: flags, payload: payload)
        }
    }

    func write(
        _ accessUnit: EncodedAccessUnit,
        metadata: Data,
        onLocalTerminal: ((TransportLocalSendOutcome) -> Void)?
    ) {
        if makeFrame == nil {
            transport.sendLogicalMessage(parts: [
                FrameCodec.encodeHeader(
                    channel: Channel.video.rawValue,
                    flags: accessUnit.isKeyframe ? FrameFlags.keyframe.rawValue : 0,
                    payloadLength: metadata.count + accessUnit.data.count),
                metadata, accessUnit.data,
            ], localCompletion: onLocalTerminal)
            return
        }
        guard let frame = videoFrame(accessUnit, metadata: metadata) else {
            onLocalTerminal?(.failed); return }
        transport.sendLogicalMessage(parts: [frame], localCompletion: onLocalTerminal)
    }

    /// The recovery CONTROL record and its VIDEO anchor are one ordered logical message. A concurrent
    /// ping/input/control writer cannot enter between them, and completion remains local-only.
    func writeRecovery(
        _ accessUnit: EncodedAccessUnit,
        metadata: Data,
        recoveryControl: Data,
        onLocalTerminal: ((TransportLocalSendOutcome) -> Void)?
    ) {
        if makeFrame == nil {
            transport.sendLogicalMessage(parts: [
                recoveryControl,
                FrameCodec.encodeHeader(
                    channel: Channel.video.rawValue,
                    flags: accessUnit.isKeyframe ? FrameFlags.keyframe.rawValue : 0,
                    payloadLength: metadata.count + accessUnit.data.count),
                metadata, accessUnit.data,
            ], localCompletion: onLocalTerminal)
            return
        }
        guard let frame = videoFrame(accessUnit, metadata: metadata) else {
            onLocalTerminal?(.failed); return }
        transport.sendLogicalMessage(parts: [recoveryControl, frame], localCompletion: onLocalTerminal)
    }

    private func videoFrame(_ accessUnit: EncodedAccessUnit, metadata: Data) -> Data? {
        var payload = Data(capacity: metadata.count + accessUnit.data.count)
        payload.append(metadata)
        payload.append(accessUnit.data)
        return makeFrame?(.video, accessUnit.isKeyframe ? .keyframe : [], payload)
    }
}
