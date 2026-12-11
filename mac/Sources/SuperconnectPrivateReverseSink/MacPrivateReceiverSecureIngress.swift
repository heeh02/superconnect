import Foundation
import SuperconnectCore

extension MacPrivateReceiverConnectionRuntime {
    func handleWireFrameOwned(
        owner: MacReceiverTransportOwnerID,
        frame: MacReceiverWireFrame
    ) -> Bool {
        dispatchPrecondition(condition: .onQueue(transport.ownerQueue))
        guard let record = records[owner], !record.wireIngressReleased else { return false }
        let phase = record.coordinator.phase()
        switch frame {
        case .control(let flags, let payload):
            if phase == .ready || phase == .streaming {
                callbacks.onPostReadyControl(.init(
                    context: record.context,
                    flags: flags,
                    payload: payload
                ))
                return true
            }
            if case .failure(let failure) = record.coordinator.receive(frame) {
                callbacks.onEvent(.ownerFailed(record.context, .control(failure.reason)))
                return false
            }
        case .video:
            return admitOrFailOwned(record: record, frame: frame, kind: .video, phase: phase)
        case .input:
            return admitOrFailOwned(record: record, frame: frame, kind: .input, phase: phase)
        }
        return true
    }

    /// Receives bytes only from the matching owner-scoped socket generation. The secure responder
    /// coordinator opens one frame at a time; bytes arriving while an effect is outstanding remain
    /// outside Core until the completion barrier below permits the next push.
    func handleRawBytesOwned(
        owner: MacReceiverTransportOwnerID,
        generation: MacReceiverWireGeneration,
        data: Data
    ) {
        dispatchPrecondition(condition: .onQueue(transport.ownerQueue))
        guard !data.isEmpty, var record = records[owner],
              record.context.wireGeneration == generation,
              !record.wireIngressReleased else { return }
        record.pendingRawBytes.append(data)
        records[owner] = record
        drainRawOwnerOwned(owner: owner)
    }

    private func admitOrFailOwned(
        record: MacPrivateReceiverConnectionRecord,
        frame: MacReceiverWireFrame,
        kind: MacPrivateReceiverFrameKind,
        phase: PortableSessionPhase?
    ) -> Bool {
        guard phase == .ready || phase == .streaming else {
            callbacks.onEvent(.ownerFailed(
                record.context,
                .sessionNotReady(kind, phase)
            ))
            record.coordinator.transportFailed()
            return false
        }
        callbacks.onAdmittedFrame(.init(context: record.context, frame: frame))
        return true
    }

    private func drainRawOwnerOwned(owner: MacReceiverTransportOwnerID) {
        dispatchPrecondition(condition: .onQueue(transport.ownerQueue))
        guard var record = records[owner], !record.awaitingEffects,
              !record.wireIngressReleased, !record.pendingRawBytes.isEmpty else { return }
        let bytes = record.pendingRawBytes
        record.pendingRawBytes.removeAll(keepingCapacity: true)
        records[owner] = record

        switch record.coordinator.push(bytes) {
        case .failure(let failure):
            reportRawIngressFailureOwned(owner: owner, failure: failure)
        case .success(let frames):
            guard let frame = frames.first else {
                drainBufferedOrRawOwned(owner: owner)
                return
            }
            guard handleWireFrameOwned(owner: owner, frame: frame),
                  var current = records[owner], current.context == record.context else { return }
            current.awaitingEffects = true
            records[owner] = current
            current.coordinator.whenIngressReady { [weak self] in
                self?.performOnOwner { runtime in
                    runtime.resumeRawOwnerOwned(owner: owner, context: record.context)
                }
            }
        }
    }

    private func drainBufferedOrRawOwned(owner: MacReceiverTransportOwnerID) {
        dispatchPrecondition(condition: .onQueue(transport.ownerQueue))
        guard let record = records[owner], !record.awaitingEffects,
              !record.wireIngressReleased else { return }
        switch record.coordinator.pushBuffered() {
        case .failure(let failure):
            reportRawIngressFailureOwned(owner: owner, failure: failure)
        case .success(let frames):
            if let frame = frames.first {
                guard handleWireFrameOwned(owner: owner, frame: frame),
                      var current = records[owner], current.context == record.context else { return }
                current.awaitingEffects = true
                records[owner] = current
                current.coordinator.whenIngressReady { [weak self] in
                    self?.performOnOwner { runtime in
                        runtime.resumeRawOwnerOwned(owner: owner, context: record.context)
                    }
                }
            } else {
                drainRawOwnerOwned(owner: owner)
            }
        }
    }

    private func resumeRawOwnerOwned(
        owner: MacReceiverTransportOwnerID,
        context: MacPrivateSessionControlWireContext
    ) {
        dispatchPrecondition(condition: .onQueue(transport.ownerQueue))
        guard var record = records[owner], record.context == context else { return }
        record.awaitingEffects = false
        records[owner] = record
        drainBufferedOrRawOwned(owner: owner)
    }

    private func reportRawIngressFailureOwned(
        owner: MacReceiverTransportOwnerID,
        failure: MacPrivateResponderSessionCoordinatorFailure
    ) {
        guard let record = records[owner], record.context == failure.context else { return }
        switch failure.reason {
        case .wire:
            callbacks.onEvent(.ownerFailed(record.context, .control(failure.reason)))
        case .secureIngress(let reason):
            callbacks.onEvent(.ownerFailed(record.context, .wireIngress(reason)))
        default:
            callbacks.onEvent(.ownerFailed(record.context, .control(failure.reason)))
        }
    }
}
