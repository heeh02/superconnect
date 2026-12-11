import Foundation

extension IPadResponderSession {
    func receive(_ bytes: Data) {
        withLock {
            guard !terminal, !bytes.isEmpty else { return }
            guard ingress.acceptsInput else {
                queueInbound(bytes)
                return
            }
            do {
                try ingress.begin(bytes, push: pushIngress, route: { try route(&$0) })
            } catch {
                rejectInbound()
            }
        }
    }

    func completeIngress(_ completion: IPadStagedIngressCompletion?) {
        guard let completion, !terminal else { return }
        do {
            try ingress.complete(completion, push: pushIngress, route: { try route(&$0) })
            drainQueuedInbound()
        } catch {
            rejectInbound()
        }
    }

    func drainQueuedInbound() {
        while !terminal, !pendingInbound.isEmpty {
            guard ingress.acceptsInput else { return }
            let bytes = pendingInbound.removeFirst()
            pendingInboundBytes -= bytes.count
            do {
                try ingress.begin(bytes, push: pushIngress, route: { try route(&$0) })
            } catch {
                pendingInbound.insert(bytes, at: 0)
                pendingInboundBytes += bytes.count
                rejectInbound()
                return
            }
        }
    }

    private func queueInbound(_ bytes: Data) {
        guard pendingInboundBytes + bytes.count <= 256 * 1024 else {
            fail("inbound backlog exceeded")
            return
        }
        pendingInbound.append(bytes)
        pendingInboundBytes += bytes.count
    }

    func rejectInbound() {
        guard !terminal else { return }
        do { try execute(reducer.takeEffects()) }
        catch { return fail("authenticated frame effects rejected") }
        if !terminal { fail("authenticated frame rejected") }
    }
}
