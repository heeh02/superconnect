import Foundation

extension MacReceiverTransportRuntime {
    func processWireBytesOwned(
        owner: MacReceiverTransportOwnerID,
        client: ReceiverTransportClientRecord,
        data: Data
    ) {
        dispatchPrecondition(condition: .onQueue(ownerQueue))
        guard let ingress = client.wireIngress else {
            switch wireIngressMode {
            case .secureRaw:
                callbacks.onRawBytes(owner, client.wireGeneration, data)
            case .compatibilityRaw:
                callbacks.onReceive(owner, data)
            case .legacyDecoded:
                failWireOwnerOwned(
                    owner: owner,
                    generation: client.wireGeneration,
                    failure: .frameDecoderFailure
                )
            }
            return
        }
        do {
            let frames = try ingress.push(data)
            for frame in frames { callbacks.onWireFrame(owner, frame) }
        } catch let failure as MacReceiverWireIngressFailure {
            failWireOwnerOwned(owner: owner, generation: ingress.generation, failure: failure)
        } catch {
            failWireOwnerOwned(
                owner: owner,
                generation: ingress.generation,
                failure: .frameDecoderFailure
            )
        }
    }

    func failWireOwnerOwned(
        owner: MacReceiverTransportOwnerID,
        generation: MacReceiverWireGeneration,
        failure: MacReceiverWireIngressFailure
    ) {
        dispatchPrecondition(condition: .onQueue(ownerQueue))
        guard let client = clients[owner], client.wireGeneration == generation,
              !client.closing else { return }
        callbacks.onEvent(.wireIngressFailed(
            owner: owner,
            generation: generation,
            failure: failure
        ))
        _ = releaseClientOwned(owner: owner, socketAlreadyClosed: false)
    }

    func releaseWireIngressOwned(
        _ client: ReceiverTransportClientRecord,
        notify: Bool = true
    ) {
        dispatchPrecondition(condition: .onQueue(ownerQueue))
        let generation = client.wireGeneration
        client.wireIngress?.release()
        client.wireIngress = nil
        if client.wireIngressAnnounced {
            client.wireIngressAnnounced = false
            if notify {
                callbacks.onEvent(.wireIngressReleased(owner: client.owner, generation: generation))
            }
        }
    }
}
