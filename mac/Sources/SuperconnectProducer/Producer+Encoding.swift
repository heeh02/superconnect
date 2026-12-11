import Foundation
import CoreVideo

extension Producer {
    /// Must run on encodeQueue. Returns true if it dispatched a frame to the encoder (the outcome
    /// callback then releases the in-flight latch), false if it bailed before encoding (encoder
    /// build failed / stopped).
    @discardableResult
    func submit(_ frame: CapturedFrame, generation: UInt64) -> Bool {
        guard lifecycle.acceptsCallbacks(for: generation) else { return false }
        let now = Self.now()
        do {
            _ = try opticalWatermarkStage.apply(
                to: frame.pixelBuffer,
                sourceFrameID: frame.frameID,
                senderMonotonicUs: max(1, now / 1_000),
                isSynthetic: frame.isSynthetic,
                ownerGeneration: generation
            )
        } catch {
            onError?("fatal: optical evidence watermark: \(error)")
            return false
        }
        if encoder == nil {
            let w = CVPixelBufferGetWidth(frame.pixelBuffer)
            let h = CVPixelBufferGetHeight(frame.pixelBuffer)
            let enc = encoderFactory(ProducerEncoderConfiguration(
                width: w, height: h, fps: fps, bitrate: bitrate, codec: codec,
                hdr: hdr, lowLatency: lowLatency
            ))
            do { try enc.start() } catch {
                onError?("fatal: encoder start failed: \(error.localizedDescription)"); return false
            }
            // One-shot per session: which encoder actually runs this stream (FR120 audit). Non-fatal —
            // HostConnection logs it to the diag file; "fatal:" prefix is reserved for reconnect-worthy errors.
            onError?("encoder info: id=\(enc.encoderID ?? "?") hw=\(enc.usesHardwareEncoder.map { String($0) } ?? "?") "
                + "llrc=\(lowLatency) \(w)x\(h)@\(fps)")
            if !enc.configurationWarnings.isEmpty {
                onError?("encoder configuration warning: " + enc.configurationWarnings.joined(separator: "; "))
            }
            enc.onOutcome = { [weak self] outcome in
                guard let self else { return }
                self.enqueue {
                    guard self.lifecycle.acceptsCallbacks(for: generation) else { return }
                    switch outcome {
                    case .encoded(let au):
                        Self.record(au.encodeCompletedNs &- au.encodeStartedNs,
                                    in: &self.encodeSamplesNs, limit: self.maxMetricSamples)
                        // Clear the forced-keyframe latch ONLY when an IDR is actually emitted — a frame
                        // that VideoToolbox drops/errors must not swallow a Supporter UDP loss-recovery request.
                        // encodeQueue keeps this serialized with submit(). Mirrors the tablet reassembler.
                        if au.isKeyframe { self.forceNextKeyframe = false }
                        self.onEncoded?(au)
                    case .dropped(let token, _):
                        self.droppedByEncoder &+= 1
                        if token.isSynthetic {
                            self.droppedSyntheticByEncoder &+= 1
                        } else {
                            self.droppedRealByEncoder &+= 1
                        }
                    }
                    // Every submission produced exactly one outcome → release the 1-in-flight latch and
                    // pump the next latest frame (this is what bounds the pipeline at one frame).
                    self.encoding = false
                    self.pumpLatest(generation: generation)
                }
            }
            enc.onError = { [weak self] message in
                guard let self else { return }
                self.enqueue {
                    guard self.lifecycle.acceptsCallbacks(for: generation) else { return }
                    self.onError?(message)
                }
            }
            encoder = enc
            updateEncodedResolution((w, h))
            onResolution?(w, h)
        }

        if !frame.isSynthetic {
            lastRealFrameNs = now
            lastRealFrameID = frame.frameID
        }
        // Keyframes: the very first frame, plus a ~1s refresh ONLY within a short sync window after
        // the last real frame (covers a decoder that missed the connect keyframe + smear recovery
        // during active use). In deep idle (>idleSyncWindowNs static) we force no keyframes — the
        // heartbeat's P-frame resends let the encoder refine the static image to full quality and
        // hold it sharp, instead of a forced keyframe resetting it to a soft low-latency intra.
        let inSyncWindow = (now - lastRealFrameNs) < idleSyncWindowNs
        let forceKey = lastKeyframeNs == 0 || forceNextKeyframe || (inSyncWindow && (now - lastKeyframeNs) >= keyframeIntervalNs)
        lastBuffer = frame.pixelBuffer
        // FR120: submit the frame's REAL capture timestamp (host-clock domain), clamped forward by ONE
        // TICK only when needed to keep the encoder timeline strictly increasing (VT requirement; covers
        // resends and the rare non-monotonic/invalid PTS). Heartbeat resends take the HOST TIME CLOCK —
        // the same clock family as SCK's PTS, not a separate DispatchTime assumption. Output sample
        // buffers echo this PTS, so every stage — and the receiver's per-frame stats — can refer to an
        // exact desktop state.
        let candidateSec = frame.capturePTSSeconds ?? Self.hostClockSeconds()
        let ptsSec = max(candidateSec, lastSubmittedPtsSec + 1e-9)   // one tick at the 1e9 timeline
        lastSubmittedPtsSec = ptsSec
        nextAccessUnitSeq &+= 1
        let token = FrameToken(sourceFrameID: frame.frameID, accessUnitSeq: nextAccessUnitSeq,
                               submittedPTSSec: ptsSec, isSynthetic: frame.isSynthetic)
        encoder?.encode(frame.pixelBuffer, token: token, forceKeyframe: forceKey)
        lastEncodeNs = now
        if forceKey { lastKeyframeNs = now }
        // forceNextKeyframe is NOT cleared here: it stays latched until an IDR is actually EMITTED
        // (cleared in the .encoded outcome when isKeyframe==true), so a frame VideoToolbox drops or
        // errors can't swallow a UDP loss-recovery keyframe request and freeze a static-screen tablet.
        return true   // frame dispatched to the encoder; the outcome callback releases `encoding`
    }

    /// Retune the live stream. Serialized on encodeQueue with submit/heartbeat; safe before the
    /// encoder exists (the updated value is used when the lazy encoder is built in submit()).
    public func setBitrate(_ bps: Int) {
        enqueue {
            self.bitrate = bps
            self.encoder?.setBitrate(bps)
        }
    }
}
