import Foundation

extension Producer {
    public func start() async throws {
        try Task.checkCancellation()
        let (generation, startTask): (UInt64, Task<Void, Error>) = try await withCheckedThrowingContinuation { continuation in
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
                    let startTask = Task { try await self.capture.start() }
                    self.captureStartTask = startTask
                    continuation.resume(returning: (generation, startTask))
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }

        do {
            try await withTaskCancellationHandler {
                try await startTask.value
                try Task.checkCancellation()
                let stillRunning = await withCheckedContinuation { continuation in
                    enqueue {
                        continuation.resume(returning: self.lifecycle.acceptsCallbacks(for: generation))
                    }
                }
                try Task.checkCancellation()
                guard stillRunning else {
                    // The stopper owns teardown. Clearing callbacks from a late start
                    // continuation could disconnect an already-restarted generation.
                    throw CancellationError()
                }
            } onCancel: {
                // Fence callbacks promptly even if the OS start has not returned. The stopper
                // still waits for that OS operation before it reports capture fully drained.
                Task { await self.stop(expectedGeneration: generation) }
            }
        } catch {
            // A failed/cancelled old caller must never stop a later generation that another
            // caller has already started after an explicit stop completed.
            await stop(expectedGeneration: generation)
            throw error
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
        await stop(expectedGeneration: nil)
    }

    private func stop(expectedGeneration: UInt64?) async {
        let stopTask: Task<Void, Never>? = await withCheckedContinuation { continuation in
            enqueue {
                switch self.lifecycle.state {
                case .idle:
                    _ = self.lifecycle.beginStop()
                    continuation.resume(returning: nil)
                case .stopped:
                    continuation.resume(returning: nil)
                case .stopping(let generation):
                    continuation.resume(returning:
                        expectedGeneration == nil || expectedGeneration == generation
                            ? self.captureStopTask : nil
                    )
                case .running(let activeGeneration):
                    guard expectedGeneration == nil || expectedGeneration == activeGeneration else {
                        continuation.resume(returning: nil)
                        return
                    }
                    guard let generation = self.lifecycle.beginStop() else {
                        continuation.resume(returning: nil)
                        return
                    }
                    // Fence callbacks before any await. A copied capture/VT callback cannot
                    // escape while the operating system is still stopping the stream.
                    self.capture.onFrame = nil
                    self.capture.onError = nil
                    self.heartbeat?.cancel()
                    self.heartbeat = nil
                    self.pendingFrame = nil
                    self.lastBuffer = nil
                    self.forceNextKeyframe = false
                    self.opticalWatermarkStage.stop(ownerGeneration: generation)

                    let pendingStart = self.captureStartTask
                    let stopTask = Task {
                        // SCStream.startCapture is asynchronous. Calling stop before it returns
                        // can leave a subsequently-started stream alive after stop() has returned.
                        _ = try? await pendingStart?.value
                        await self.capture.stop()
                        await self.finishCaptureStop(generation: generation)
                    }
                    self.captureStopTask = stopTask
                    continuation.resume(returning: stopTask)
                }
            }
        }
        await stopTask?.value
    }

    private func finishCaptureStop(generation: UInt64) async {
        await withCheckedContinuation { continuation in
            enqueue {
                let encoder = self.encoder
                self.encoder = nil
                // CompleteFrames emits all VT outcomes before returning. They are already fenced;
                // the queued finalizer also waits for those outcome callbacks to leave encodeQueue.
                encoder?.stop()
                self.enqueue {
                    self.encoding = false
                    self.captureStartTask = nil
                    self.captureStopTask = nil
                    self.lifecycle.finishStop(generation: generation)
                    continuation.resume()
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
