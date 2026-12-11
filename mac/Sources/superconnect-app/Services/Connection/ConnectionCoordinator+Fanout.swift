extension ConnectionCoordinator {
    /// Tear down every link (app teardown).
    func disconnectAll() {
        for id in Array(conns.keys) { disconnect(deviceID: id) }
        for connection in pendingPrimaryRestores.values {
            connection.engine.setPrimaryDisplay(false)
        }
    }

    /// System wake rebuilds each live source pipeline independently.
    func reconnectAllForWake() {
        for mc in conns.values { mc.engine.wakeReconnect() }
    }

    func applyBitrate(_ mbps: Int) {
        for mc in conns.values { mc.engine.setBitrate(mbps) }
    }

    func applyLowLatency(_ on: Bool) {
        for mc in conns.values { mc.engine.setLowLatencyEnabled(on) }
    }
}
