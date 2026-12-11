import Foundation
import SuperconnectCore

/// One owner, one active Rust frame-decoder handle. This object has no socket, Session, JSON,
/// crypto, codec or UI dependency and is called only by the transport's serial owner.
final class ReceiverWireIngressDecoder {
    let generation: MacReceiverWireGeneration
    private var decoder: FrameDecoder?

    init(generation: MacReceiverWireGeneration) {
        self.generation = generation
        self.decoder = FrameDecoder()
    }

    func push(_ bytes: Data) throws -> [MacReceiverWireFrame] {
        guard let decoder else { throw MacReceiverWireIngressFailure.frameDecoderFailure }
        let frames: [Frame]
        do {
            frames = try decoder.push(bytes)
        } catch FrameError.payloadTooLarge(let length) {
            throw MacReceiverWireIngressFailure.framePayloadTooLarge(length)
        } catch {
            throw MacReceiverWireIngressFailure.frameDecoderFailure
        }
        // Validate the full batch before publishing any callback. One malformed coalesced record can
        // never leak a valid prefix from the same socket read above the fail-closed boundary.
        return try frames.map(Self.validate)
    }

    func release() {
        decoder = nil
    }

    private static func validate(_ frame: Frame) throws -> MacReceiverWireFrame {
        try MacReceiverWireFrame.validated(frame)
    }
}
