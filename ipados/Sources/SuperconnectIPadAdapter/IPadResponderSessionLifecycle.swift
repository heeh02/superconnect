import Foundation

extension IPadResponderSession {
    func fail(_ message: String) {
        guard !terminal else { return }
        terminal = true; ready = false; ingress.cancel(); timer?.cancel(); timer = nil
        capability?.close(); capability = nil
        intentCapability?.close(); intentCapability = nil
        pendingInbound.removeAll(keepingCapacity: false); pendingInboundBytes = 0
        mediaRecoveryState.clear()
        clearSensitiveState()
        publish(.failed(message)); transport.cancel()
    }

    func publish(_ state: IPadResponderState) { onState?(state) }
    func withLock<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock(); defer { lock.unlock() }; return try body()
    }
}
