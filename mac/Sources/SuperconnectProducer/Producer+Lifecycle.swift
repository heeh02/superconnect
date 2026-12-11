import Foundation

extension Producer {
    public func start() async throws {
        let generation = try await withCheckedThrowingContinuation { continuation in
            enqueue { [self] in
                do {
                    let generation = try self.lifecycle.beginStart()
                    self.resetSessionState()
                    do {
                        try self.opticalWatermarkStage.begin(ownerGeneration: generation)
                    } catch {
                        if let stoppingGeneration = self.lifecycle.beginStop() {
                            self.lifecycle.finishStop(generation: stoppingGeneration)
                        }
                        throw error
                    }
                    self.installCaptureCallbacks(generation: generation)
                    self.heartbeat = self.heartbeatFactory(self.encodeQueue) { [weak self] in
                        guard let self else { return }
                        self.enqueue { self.handleHeartbeat(generation: generation) }
                    }
                    continuation.resume(returning: generation)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }

        do {
            try await capture.start()
        } catch {
            await stop()
            throw error
        }

        let stillRunning = await withCheckedContinuation { continuation in
            enqueue {
                continuation.resume(returning: self.lifecycle.acceptsCallbacks(for: generation))
            }
        }
        guard stillRunning else {
            capture.onFrame = nil
            capture.onError = nil
            await capture.stop()
            throw CancellationError()
        }
    }

    /// Must run on encodeQueue. Reset every session-owned fact before installing callbacks for a
    /// new generation; configuration such as the latest requested bitrate intentionally survives.
    func resetSessionState() {
        encoder = nil
        heartbeat = nil
        lastBuffer = nil
        lastEncodeNs = 0
        lastKeyframeNs = 0
        lastRealFrameNs = 0
        lastRealFrameID = 0
        lastSubmittedPtsSec = 0
        nextAccessUnitSeq = 0
        forceNextKeyframe = false
        pendingFrame = nil
        encoding = false
        droppedBeforeEncode = 0
        droppedByEncoder = 0
        droppedRealByEncoder = 0
        droppedSyntheticByEncoder = 0
        queueAgeSamplesNs = []
        encodeSamplesNs = []
        updateEncodedResolution(nil)
    }

    /// Install set-once driver callbacks carrying this session generation. Even if a platform
    /// callback was already copied when stop disconnects the driver, it becomes a queue-confined no-op.
    func installCaptureCallbacks(generation: UInt64) {
        capture.onFrame = { [weak self] frame in
            guard let self else { return }
            self.enqueue {
                guard self.lifecycle.acceptsCallbacks(for: generation) else { return }
                if self.pendingFrame != nil { self.droppedBeforeEncode &+= 1 }
                self.pendingFrame = frame
                self.pumpLatest(generation: generation)
            }
        }
        capture.onError = { [weak self] message in
            guard let self else { return }
            self.enqueue {
                guard self.lifecycle.acceptsCallbacks(for: generation) else { return }
                self.onError?("fatal: capture: " + message)
            }
        }
    }

    public func stop() async {
        // Disconnect driver callbacks before asking ScreenCaptureKit to stop. A callback already copied
        // by the output queue still carries its generation and is rejected on encodeQueue below.
        capture.onFrame = nil
        capture.onError = nil
        await capture.stop()

        await withCheckedContinuation { continuation in
            enqueue {
                switch self.lifecycle.state {
                case .idle:
                    _ = self.lifecycle.beginStop()
                    continuation.resume()
                case .stopped:
                    continuation.resume()
                case .stopping:
                    // The first stopper enqueued its finalizer immediately after the synchronous VT
                    // drain. Queue FIFO therefore places this waiter after that finalizer without
                    // retaining an unbounded continuation list in Producer state.
                    self.enqueue { continuation.resume() }
                case .running:
                    guard let generation = self.lifecycle.beginStop() else {
                        continuation.resume()
                        return
                    }
                    self.heartbeat?.cancel()
                    self.heartbeat = nil
                    self.pendingFrame = nil
                    self.lastBuffer = nil
                    self.forceNextKeyframe = false
                    self.opticalWatermarkStage.stop(ownerGeneration: generation)

                    let encoder = self.encoder
                    self.encoder = nil
                    // VideoEncoder.stop calls CompleteFrames(.invalid): every pending VT callback is
                    // emitted before this returns. Each callback only enqueues a generation-tagged
                    // outcome, so the finalizer below is a real completion barrier, not an empty sync.
                    encoder?.stop()
                    self.enqueue {
                        self.encoding = false
                        self.lifecycle.finishStop(generation: generation)
                        continuation.resume()
                    }
                }
            }
        }
    }

    /// DispatchWorkItem keeps this Swift-5 package's queue handoff explicit without claiming the
    /// whole Producer (which exposes set-once callbacks) is generally Sendable. Every mutable media
    /// fact is still touched only by work executed on encodeQueue.
    func enqueue(_ operation: @escaping () -> Void) {
        encodeQueue.async(execute: DispatchWorkItem(block: operation))
    }
}
