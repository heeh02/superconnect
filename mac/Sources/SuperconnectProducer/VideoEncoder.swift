import Foundation
import VideoToolbox
import CoreMedia
import CoreVideo

/// Negotiated video codec. Extensible (AV1 etc. later).
public enum VideoCodec: String {
    case h264
    case hevc
}

/// Hardware video encoder (VideoToolbox) tuned for low latency.
/// Emits an Annex-B elementary stream; on keyframes it prepends the parameter
/// sets (H.264 SPS/PPS, or HEVC VPS/SPS/PPS) so a late/just-synced decoder can
/// initialize. Codec is chosen from the negotiated capabilities.
///
/// FrameIdentityV1: every submission carries a `FrameToken` and ends in EXACTLY ONE
/// `onOutcome` callback (`.encoded` / `.dropped(reason)`) — the token travels through the
/// per-submission completion closure, so no cross-frame FIFO ordering assumption exists
/// (safe for a future >1-in-flight experiment matrix).
public final class VideoEncoder {
    private static let dataRateWindowSeconds = 0.5
    private let width: Int32
    private let height: Int32
    private let fps: Int32
    private var bitrate: Int32
    private let codec: VideoCodec
    private let hdr: Bool                 // HEVC Main10 + BT.2020/PQ when true
    private let lowLatency: Bool
    private var session: VTCompressionSession?
    /// Property keys the ACTUAL session's encoder supports (from VTSessionCopySupportedPropertyDictionary).
    /// Optional tuning keys are only ever set when present here — no more -12900 guessing on beta OSes.
    private var supportedProps: CFDictionary?
    public private(set) var configurationWarnings: [String] = []
    public private(set) var usesHardwareEncoder: Bool?
    /// The concrete encoder VideoToolbox selected — read back from the LIVE session
    /// (kVTCompressionPropertyKey_EncoderID), so it always describes what actually runs,
    /// not a pre-creation probe of a possibly different configuration.
    public private(set) var encoderID: String?

    /// Fired EXACTLY ONCE per submitted frame (success or drop) — releases the Producer's
    /// in-flight latch AND carries the frame's token, so drop accounting needs no ordering guess.
    public var onOutcome: ((EncodeOutcome) -> Void)?
    public var onError: ((String) -> Void)?

    public init(width: Int, height: Int, fps: Int = 60, bitrate: Int = 50_000_000,
                codec: VideoCodec = .h264, hdr: Bool = false, lowLatency: Bool = false) {
        self.width = Int32(width)
        self.height = Int32(height)
        self.fps = Int32(fps)
        self.bitrate = Int32(bitrate)
        self.codec = codec
        self.hdr = hdr && codec == .hevc   // HDR only on the HEVC path
        self.lowLatency = lowLatency
    }

    public func start() throws {
        configurationWarnings = []
        // FR120 audit: EVERY real-time mode requires the hardware encoder. Per Apple, creation WITH
        // the requirement fails when the platform lacks HW encode, when the CONFIG is unsupported, or
        // when the (single) HW encoder is busy — three very different causes. The old code retried
        // WITHOUT the requirement on ANY failure, silently landing on 2880×1920 software HEVC (CPU
        // pegged, hundreds of ms of latency) while telemetry still implied hardware. A real-time
        // projection stream must instead FAIL LOUDLY; a software fallback belongs to a separate
        // diagnostics mode, not to the production path.
        var encoderSpec: [CFString: Any] = [
            kVTVideoEncoderSpecification_RequireHardwareAcceleratedVideoEncoder: kCFBooleanTrue!,
        ]
        if lowLatency {
            // UDP path ONLY: LLRC keeps per-frame sizes predictable for the pacer and buys zero
            // internal queueing. The wired/TCP path intentionally leaves it OFF — measured on
            // M5/macOS 27 it costs ~4 ms/frame and ~25% of encoder throughput (18.5 vs 14.5 ms at
            // 2880×1920 HEVC, direct-feed bench), and the byte-budget send-gate already owns
            // backpressure there, so LLRC's strict rate adherence pays for nothing.
            encoderSpec[kVTVideoEncoderSpecification_EnableLowLatencyRateControl] = kCFBooleanTrue!
        }
        let codecType = codec == .hevc ? kCMVideoCodecType_HEVC : kCMVideoCodecType_H264
        var session: VTCompressionSession?
        let status = VTCompressionSessionCreate(
            allocator: kCFAllocatorDefault,
            width: width, height: height,
            codecType: codecType,
            encoderSpecification: encoderSpec as CFDictionary,
            imageBufferAttributes: nil,
            compressedDataAllocator: nil,
            outputCallback: nil, refcon: nil,
            compressionSessionOut: &session)
        guard status == noErr, let session else {
            throw NSError(domain: "superconnect.encoder", code: Int(status),
                          userInfo: [NSLocalizedDescriptionKey:
                            "hardware H.264/HEVC encoder unavailable for \(width)×\(height) \(codec.rawValue) "
                            + "(VTCompressionSessionCreate failed: \(status)). No software fallback in the "
                            + "real-time path — check for a conflicting encoder session or an unsupported config."])
        }
        usesHardwareEncoder = true   // creation succeeded WITH the requirement — hardware by contract

        // The session's own capability surface: encoder id + the property keys THIS encoder supports.
        var dict: CFDictionary?
        if VTSessionCopySupportedPropertyDictionary(session, supportedPropertyDictionaryOut: &dict) == noErr {
            supportedProps = dict
        }
        // VTSessionCopyProperty exposes a `void *` out parameter and returns a retained CF object.
        // Model that ownership explicitly: taking `&Optional<AnyObject>` triggers an unsafe Swift
        // diagnostic and obscures the required +1 consumption.
        var encoderIDValue: Unmanaged<CFTypeRef>?
        let encoderIDStatus = withUnsafeMutablePointer(to: &encoderIDValue) { output in
            VTSessionCopyProperty(
                session,
                key: kVTCompressionPropertyKey_EncoderID,
                allocator: kCFAllocatorDefault,
                valueOut: UnsafeMutableRawPointer(output)
            )
        }
        if encoderIDStatus == noErr, let encoderIDValue {
            encoderID = encoderIDValue.takeRetainedValue() as? String
        }

        func set(_ name: String, _ key: CFString, _ value: CFTypeRef) {
            let status = VTSessionSetProperty(session, key: key, value: value)
            if status != noErr { configurationWarnings.append("\(name)=\(status)") }
        }
        /// Set an OPTIONAL tuning property only when the selected encoder advertises support;
        /// record a note (not a failure) when it doesn't so the audit log shows what was skipped.
        func setIfSupported(_ name: String, _ key: CFString, _ value: CFTypeRef) {
            guard let props = supportedProps,
                  CFDictionaryContainsKey(props, Unmanaged.passUnretained(key).toOpaque()) else {
                configurationWarnings.append("\(name) skipped (unsupported by \(encoderID ?? "encoder"))")
                return
            }
            set(name, key, value)
        }
        set("RealTime", kVTCompressionPropertyKey_RealTime, kCFBooleanTrue)
        set("AllowFrameReordering", kVTCompressionPropertyKey_AllowFrameReordering, kCFBooleanFalse)
        set("ProfileLevel", kVTCompressionPropertyKey_ProfileLevel,
            codec == .hevc ? (hdr ? kVTProfileLevel_HEVC_Main10_AutoLevel : kVTProfileLevel_HEVC_Main_AutoLevel)
                           : kVTProfileLevel_H264_High_AutoLevel)
        // HDR10: BT.2020 primaries + PQ transfer, signalled in the bitstream VUI so the
        // tablet's decoder/compositor present it as HDR. Metadata SEI is auto-inserted.
        if hdr {
            set("ColorPrimaries", kVTCompressionPropertyKey_ColorPrimaries, kCVImageBufferColorPrimaries_ITU_R_2020)
            set("TransferFunction", kVTCompressionPropertyKey_TransferFunction, kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ)
            set("YCbCrMatrix", kVTCompressionPropertyKey_YCbCrMatrix, kCVImageBufferYCbCrMatrix_ITU_R_2020)
            if #available(macOS 11.0, *) {
                set("HDRMetadataInsertionMode", kVTCompressionPropertyKey_HDRMetadataInsertionMode,
                    kVTHDRMetadataInsertionMode_Auto)
            }
        }
        setIfSupported("MaxFrameDelayCount", kVTCompressionPropertyKey_MaxFrameDelayCount, NSNumber(value: 0))
        set("AverageBitRate", kVTCompressionPropertyKey_AverageBitRate, NSNumber(value: bitrate))
        // Short-window byte ceiling so a single frame's VBV overshoot can't burst far above what the
        // link drains per interval. History: a 0.25s/1× cap CLIPS the IDR to a decodable size (the
        // pre-pacer green-screen lesson). Widened to 0.5s because IDRs always ride reliable TCP and
        // the UDP pacer spreads every frame — a large IDR can no longer microburst the Wi-Fi link, and
        // real-content H.264 IDRs at 2880×1920 want the headroom. NOTE: the macOS 27/M5 "100% of
        // frames dropped" failure was NOT this window — it was H.264@120 fps exceeding the encoder's
        // ≈92 fps cap at 2880×1920 (bench-verified with DataRateLimits removed); see displayConfig.
        setIfSupported("DataRateLimits", kVTCompressionPropertyKey_DataRateLimits, Self.dataRateLimits(for: Int(bitrate)))
        setIfSupported("ExpectedFrameRate", kVTCompressionPropertyKey_ExpectedFrameRate, NSNumber(value: fps))
        // Low latency: bias the HW encoder toward speed (fewer mode-decision passes) over peak quality —
        // shaves per-frame encode wall-clock and yields smaller, more uniform frames (helps the byte cap).
        setIfSupported("PrioritizeEncodingSpeedOverQuality",
            kVTCompressionPropertyKey_PrioritizeEncodingSpeedOverQuality,
            lowLatency ? kCFBooleanTrue : kCFBooleanFalse)

        let prepareStatus = VTCompressionSessionPrepareToEncodeFrames(session)
        guard prepareStatus == noErr else {
            VTCompressionSessionInvalidate(session)
            throw NSError(domain: "superconnect.encoder", code: Int(prepareStatus),
                          userInfo: [NSLocalizedDescriptionKey:
                            "VTCompressionSessionPrepareToEncodeFrames failed (\(prepareStatus))"])
        }
        self.session = session
    }

    public func encode(_ pixelBuffer: CVPixelBuffer, token: FrameToken, forceKeyframe: Bool = false) {
        let startedNs = DispatchTime.now().uptimeNanoseconds
        guard let session else {
            onOutcome?(.dropped(token, .noSession))   // still release the producer's in-flight latch
            return
        }
        var props: CFDictionary?
        if forceKeyframe { props = [kVTEncodeFrameOptionKey_ForceKeyFrame: kCFBooleanTrue!] as CFDictionary }
        let status = VTCompressionSessionEncodeFrame(
            session, imageBuffer: pixelBuffer,
            presentationTimeStamp: CMTime(seconds: token.submittedPTSSec, preferredTimescale: 1_000_000_000),
            duration: .invalid,
            frameProperties: props, infoFlagsOut: nil
        ) { [weak self] status, infoFlags, sampleBuffer in
            guard let self else { return }
            // Exactly ONE outcome per submission — this is the producer's in-flight release.
            if infoFlags.contains(.frameDropped) {
                self.onOutcome?(.dropped(token, .encoderDropped))
                return
            }
            // status != noErr is a real encode failure. A noErr callback with a NIL sampleBuffer is NOT
            // an error — VideoToolbox delivers that for a dropped / no-output frame (common under
            // RealTime + MaxFrameDelayCount:0); report it as a drop, not an error. (Treating nil-sb as
            // an error made every dropped frame look fatal and, once onError was wired, caused a
            // teardown→reconnect storm.)
            if status != noErr {
                self.onError?("encode failed (\(status))")
                self.onOutcome?(.dropped(token, .encodeFailed))
                return
            }
            guard let sb = sampleBuffer else {
                self.onOutcome?(.dropped(token, .noSampleBuffer))
                return
            }
            let completedNs = DispatchTime.now().uptimeNanoseconds
            if let au = self.emit(sb, token: token, startedNs: startedNs, completedNs: completedNs) {
                self.onOutcome?(.encoded(au))
            } else {
                // The guards in emit() failed — without this the frame was counted "complete" while
                // nothing was ever sent, silently desyncing every downstream counter.
                self.onOutcome?(.dropped(token, .annexBConversionFailed))
            }
        }
        // If EncodeFrame REJECTS the frame synchronously, the completion handler will NOT run — emit
        // the drop outcome here so the producer's coalescing can't stall (and report it once, non-fatal).
        if status != noErr {
            onError?("encode submit failed (\(status))")
            onOutcome?(.dropped(token, .rejectedSynchronously))
        }
    }

    public func stop() {
        if let session {
            VTCompressionSessionCompleteFrames(session, untilPresentationTimeStamp: .invalid)
            VTCompressionSessionInvalidate(session)
        }
        session = nil
        supportedProps = nil
    }

    /// Live bitrate change (AverageBitRate is a dynamic property — no session rebuild). MUST be
    /// called on the owning queue (Producer.encodeQueue) that creates `session` and runs encode().
    /// If the session isn't started yet, the stored value is applied in start().
    public func setBitrate(_ bps: Int) {
        bitrate = Int32(bps)
        guard let session else { return }
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_AverageBitRate,
                             value: NSNumber(value: bitrate))
        if let props = supportedProps,
           CFDictionaryContainsKey(props, Unmanaged.passUnretained(kVTCompressionPropertyKey_DataRateLimits).toOpaque()) {
            VTSessionSetProperty(session, key: kVTCompressionPropertyKey_DataRateLimits,
                                 value: Self.dataRateLimits(for: Int(bitrate)))
        }
    }

    static func dataRateLimitBytes(for bitrate: Int) -> Int {
        max(1, Int(Double(max(0, bitrate)) / 8.0 * dataRateWindowSeconds))
    }

    private static func dataRateLimits(for bitrate: Int) -> CFArray {
        [
            NSNumber(value: dataRateLimitBytes(for: bitrate)),
            NSNumber(value: dataRateWindowSeconds),
        ] as CFArray
    }

    // MARK: - AVCC/HVCC → Annex-B

    private static let startCode: [UInt8] = [0x00, 0x00, 0x00, 0x01]

    private func paramSetInfo(_ fmt: CMFormatDescription) -> (count: Int, nalLen: Int32) {
        var count = 0
        var nalLen: Int32 = 4
        if codec == .hevc {
            CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(fmt, parameterSetIndex: 0,
                parameterSetPointerOut: nil, parameterSetSizeOut: nil,
                parameterSetCountOut: &count, nalUnitHeaderLengthOut: &nalLen)
        } else {
            CMVideoFormatDescriptionGetH264ParameterSetAtIndex(fmt, parameterSetIndex: 0,
                parameterSetPointerOut: nil, parameterSetSizeOut: nil,
                parameterSetCountOut: &count, nalUnitHeaderLengthOut: &nalLen)
        }
        return (count, nalLen)
    }

    private func parameterSet(_ fmt: CMFormatDescription, _ index: Int) -> (ptr: UnsafePointer<UInt8>?, size: Int) {
        var ptr: UnsafePointer<UInt8>?
        var size = 0
        if codec == .hevc {
            CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(fmt, parameterSetIndex: index,
                parameterSetPointerOut: &ptr, parameterSetSizeOut: &size,
                parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil)
        } else {
            CMVideoFormatDescriptionGetH264ParameterSetAtIndex(fmt, parameterSetIndex: index,
                parameterSetPointerOut: &ptr, parameterSetSizeOut: &size,
                parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil)
        }
        return (ptr, size)
    }

    /// Convert the sample buffer to Annex-B and return the finished access unit; nil when any
    /// conversion step failed (the caller reports `.annexBConversionFailed` — never a silent success).
    private func emit(_ sb: CMSampleBuffer, token: FrameToken,
                      startedNs: UInt64, completedNs: UInt64) -> EncodedAccessUnit? {
        let sampleSync: VideoSampleSync = {
            guard let attachments = CMSampleBufferGetSampleAttachmentsArray(
                sb,
                createIfNecessary: false
            ) as? [[CFString: Any]],
                let rawNotSync = attachments.first?[kCMSampleAttachmentKey_NotSync]
            else { return .missing }
            if let notSync = rawNotSync as? Bool { return notSync ? .notSync : .sync }
            if let notSync = rawNotSync as? NSNumber { return notSync.boolValue ? .notSync : .sync }
            return .missing
        }()

        let fmt = CMSampleBufferGetFormatDescription(sb)
        let prefix = fmt.map { Int(paramSetInfo($0).nalLen) } ?? 4
        guard prefix >= 1, prefix <= 4 else { return nil }

        guard let blockBuffer = CMSampleBufferGetDataBuffer(sb) else { return nil }
        let total = CMBlockBufferGetDataLength(blockBuffer)
        guard total > 0 else { return nil }

        // Fast path: the HW encoder's block buffer is almost always one contiguous run, so walk the
        // length-prefixed NALs IN PLACE and skip the full-frame scratch memcpy entirely (one less
        // ~0.2–0.5 ms copy on every frame, biggest on IDRs). Non-contiguous buffers fall through to
        // the original copy path.
        let converted: ValidatedVideoAccessUnit
        var dataPtr: UnsafeMutablePointer<Int8>?
        var runLength = 0
        let ptrStatus = CMBlockBufferGetDataPointer(blockBuffer, atOffset: 0, lengthAtOffsetOut: &runLength,
                                                    totalLengthOut: nil, dataPointerOut: &dataPtr)
        do {
            if ptrStatus == noErr, let dataPtr, runLength >= total {
                let bytes = UnsafeBufferPointer(
                    start: UnsafeRawPointer(dataPtr).assumingMemoryBound(to: UInt8.self),
                    count: total
                )
                converted = try VideoAccessUnitConverter.convert(
                    bytes,
                    codec: codec,
                    nalLengthFieldBytes: prefix,
                    sampleSync: sampleSync
                )
            } else {
                var bytes = [UInt8](repeating: 0, count: total)
                let status = bytes.withUnsafeMutableBytes { raw -> OSStatus in
                    CMBlockBufferCopyDataBytes(
                        blockBuffer,
                        atOffset: 0,
                        dataLength: total,
                        destination: raw.baseAddress!
                    )
                }
                guard status == noErr else { return nil }
                converted = try bytes.withUnsafeBufferPointer { buffer in
                    try VideoAccessUnitConverter.convert(
                        buffer,
                        codec: codec,
                        nalLengthFieldBytes: prefix,
                        sampleSync: sampleSync
                    )
                }
            }
        } catch {
            return nil
        }

        var out = Data()
        if converted.isKeyframe, let fmt { out.append(parameterSetsAnnexB(fmt)) }
        out.append(converted.annexB)
        return EncodedAccessUnit(token: token, data: out, isKeyframe: converted.isKeyframe,
                                 encodeStartedNs: startedNs, encodeCompletedNs: completedNs)
    }

    private func parameterSetsAnnexB(_ fmt: CMFormatDescription) -> Data {
        var out = Data()
        let count = paramSetInfo(fmt).count
        for i in 0..<count {
            let (ptr, size) = parameterSet(fmt, i)
            if let p = ptr {
                out.append(contentsOf: VideoEncoder.startCode)
                out.append(p, count: size)
            }
        }
        return out
    }
}
