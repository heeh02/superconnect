import CoreMedia

extension Producer {
    /// Must run on encodeQueue. The production DispatchSource and test heartbeat both enter here,
    /// so timer cancellation racing an already-delivered tick is generation-safe.
    func handleHeartbeat(generation: UInt64) {
        guard lifecycle.acceptsCallbacks(for: generation), let pixelBuffer = lastBuffer else { return }
        // Idle resend ONLY when nothing real is already queued and we've been idle past the threshold.
        if pendingFrame == nil, Self.now() - lastEncodeNs >= idleResendNs {
            pendingFrame = CapturedFrame(pixelBuffer: pixelBuffer, frameID: lastRealFrameID,
                                         capturePTS: .invalid,
                                         displayTimeTicks: 0, dirtyRects: [],
                                         receivedHostNs: Self.now(), isSynthetic: true)
            pumpLatest(generation: generation)
        }
    }

    /// Encode the most-recent pending frame IFF none is already in flight — the heart of the coalescing
    /// that bounds pipeline latency at one frame. The in-flight latch (`encoding`) is released by the
    /// encoder's per-submission outcome callback, which then re-pumps the next latest frame.
    /// A closed `sendGate` leaves `pendingFrame` in place (newer captures keep overwriting it) so the
    /// frame eventually encoded after the gate opens is always the FRESHEST one.
    /// MUST run on encodeQueue.
    func pumpLatest(generation: UInt64) {
        guard lifecycle.acceptsCallbacks(for: generation), !encoding,
              sendGate?() ?? true, let frame = pendingFrame else { return }
        pendingFrame = nil
        encoding = true
        let now = Self.now()
        // True content age when SCK gave us a presentation time (host-clock domain, same as DispatchTime
        // uptime); falls back to callback-arrival age for heartbeat resends / missing PTS.
        let ageNs: UInt64 = frame.capturePTSSeconds.map {
            UInt64(max(0.0, Double(now) / 1_000_000_000.0 - $0) * 1_000_000_000.0)
        } ?? (now &- frame.receivedHostNs)
        Self.record(ageNs, in: &queueAgeSamplesNs, limit: maxMetricSamples)
        if !submit(frame, generation: generation) {
            encoding = false   // submit bailed (encoder build failed / stopped) → don't strand the pipeline
        }
    }

    /// Force the next encoded frame to be a keyframe (IDR) — Supporter low-latency loss recovery, called when
    /// the tablet's UDP receiver reports lost video. Serialized on encodeQueue with submit.
    public func forceKeyframe() {
        enqueue {
            guard case .running = self.lifecycle.state else { return }
            self.forceNextKeyframe = true
        }
    }

    /// Re-arm the pipeline when an external `sendGate` re-opens (e.g. the previous TCP video send
    /// drained). Serialized on encodeQueue; a cheap no-op when nothing is pending or a frame is
    /// already in flight.
    public func kick() {
        enqueue {
            guard case .running(let generation) = self.lifecycle.state else { return }
            self.pumpLatest(generation: generation)
        }
    }
}
