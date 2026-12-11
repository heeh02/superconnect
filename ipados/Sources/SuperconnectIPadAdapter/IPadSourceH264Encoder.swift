import CoreMedia
import CoreVideo
import Foundation
import VideoToolbox

public struct IPadSourceEncodedUnit: @unchecked Sendable {
    public let accessUnit: Data
    public let presentationTimeStamp: CMTime
    public let duration: CMTime
    public let isKeyframe: Bool
    public let captureTimeMS: UInt32?

    public init(
        accessUnit: Data,
        presentationTimeStamp: CMTime,
        duration: CMTime,
        isKeyframe: Bool,
        captureTimeMS: UInt32? = nil
    ) {
        self.accessUnit = accessUnit
        self.presentationTimeStamp = presentationTimeStamp
        self.duration = duration
        self.isKeyframe = isKeyframe
        self.captureTimeMS = captureTimeMS
    }
}

public enum IPadSourceH264EncoderError: Error, Equatable, Sendable {
    case invalidSampleBuffer
    case notStarted
    case session(OSStatus)
    case prepare(OSStatus)
    case encode(OSStatus)
    case pixelBufferDimensions(
        expectedWidth: Int,
        expectedHeight: Int,
        actualWidth: Int,
        actualHeight: Int
    )
    case frameDropped
    case malformedOutput
}

/// Owns one real VideoToolbox H.264 compression session and emits Annex-B access units.
/// The encoder has no transport or record-layer knowledge; a later source session owns that seam.
public final class IPadSourceH264Encoder: @unchecked Sendable {
    public typealias OutputHandler = @Sendable (
        Result<IPadSourceEncodedUnit, IPadSourceH264EncoderError>
    ) -> Void

    private static let startCode: [UInt8] = [0, 0, 0, 1]
    private let width: Int32
    private let height: Int32
    private let frameRate: Int32
    private let bitrate: Int32
    private let queue = DispatchQueue(label: "superconnect.ipad.source.encoder")
    private let callbackQueue = DispatchQueue(label: "superconnect.ipad.source.encoder.callback")
    private let queueKey = DispatchSpecificKey<Void>()
    private let stateLock = NSLock()
    private let handlerLock = NSLock()
    private var session: VTCompressionSession?
    private var stopped = true
    private var acceptsCallbacks = false
    private var forceNextKeyframe = false
    private var outputHandler: OutputHandler?

    private final class PixelBufferBox: @unchecked Sendable {
        let value: CVPixelBuffer

        init(_ value: CVPixelBuffer) {
            self.value = value
        }
    }

    private final class SampleBufferBox: @unchecked Sendable {
        let value: CMSampleBuffer

        init(_ value: CMSampleBuffer) {
            self.value = value
        }
    }

    public var onOutput: OutputHandler? {
        get {
            handlerLock.lock()
            defer { handlerLock.unlock() }
            return outputHandler
        }
        set {
            handlerLock.lock()
            outputHandler = newValue
            handlerLock.unlock()
        }
    }

    public init(
        width: Int32,
        height: Int32,
        frameRate: Int32 = 60,
        bitrate: Int32 = 8_000_000,
        onOutput: OutputHandler? = nil
    ) {
        precondition(width > 0 && height > 0 && frameRate > 0 && bitrate > 0)
        self.width = width
        self.height = height
        self.frameRate = frameRate
        self.bitrate = bitrate
        outputHandler = onOutput
        queue.setSpecific(key: queueKey, value: ())
    }

    deinit {
        stop()
    }

    public func start() throws {
        if DispatchQueue.getSpecific(key: queueKey) != nil {
            try startOnQueue()
            return
        }
        var failure: Error?
        queue.sync {
            do {
                try startOnQueue()
            } catch {
                failure = error
            }
        }
        if let failure { throw failure }
    }

    public func requestKeyframe() {
        queue.async { [weak self] in
            self?.forceNextKeyframe = true
        }
    }

    public func encode(sampleBuffer: CMSampleBuffer, forceKeyframe: Bool = false) {
        guard sampleBuffer.isValid,
              let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else {
            report(.failure(.invalidSampleBuffer))
            return
        }
        encode(
            pixelBuffer: pixelBuffer,
            presentationTimeStamp: CMSampleBufferGetPresentationTimeStamp(sampleBuffer),
            duration: CMSampleBufferGetDuration(sampleBuffer),
            forceKeyframe: forceKeyframe
        )
    }

    public func encode(
        pixelBuffer: CVPixelBuffer,
        presentationTimeStamp: CMTime,
        duration: CMTime = .invalid,
        forceKeyframe: Bool = false
    ) {
        let pixelBufferBox = PixelBufferBox(pixelBuffer)
        queue.async { [weak self] in
            self?.encodeOnQueue(
                pixelBuffer: pixelBufferBox.value,
                presentationTimeStamp: presentationTimeStamp,
                duration: duration,
                forceKeyframe: forceKeyframe
            )
        }
    }

    public func stop() {
        if DispatchQueue.getSpecific(key: queueKey) != nil {
            stopOnQueue()
        } else {
            queue.sync { stopOnQueue() }
        }
    }

    private func startOnQueue() throws {
        guard session == nil else { return }
        stopped = false
        setAcceptsCallbacks(true)

        var created: VTCompressionSession?
        let status = VTCompressionSessionCreate(
            allocator: kCFAllocatorDefault,
            width: width,
            height: height,
            codecType: kCMVideoCodecType_H264,
            encoderSpecification: nil,
            imageBufferAttributes: nil,
            compressedDataAllocator: nil,
            outputCallback: nil,
            refcon: nil,
            compressionSessionOut: &created
        )
        guard status == noErr, let created else {
            stopped = true
            setAcceptsCallbacks(false)
            throw IPadSourceH264EncoderError.session(status)
        }

        let properties: [(key: CFString, value: CFTypeRef, allowUnsupported: Bool)] = [
            (kVTCompressionPropertyKey_RealTime, kCFBooleanTrue, false),
            (kVTCompressionPropertyKey_AllowFrameReordering, kCFBooleanFalse, false),
            (kVTCompressionPropertyKey_MaxFrameDelayCount, NSNumber(value: 0), true),
            (kVTCompressionPropertyKey_ProfileLevel, kVTProfileLevel_H264_Main_AutoLevel, false),
            (kVTCompressionPropertyKey_AverageBitRate, NSNumber(value: bitrate), false),
            (kVTCompressionPropertyKey_ExpectedFrameRate, NSNumber(value: frameRate), false),
        ]
        for (key, value, allowUnsupported) in properties {
            let propertyStatus = VTSessionSetProperty(created, key: key, value: value)
            guard propertyStatus == noErr
                    || (allowUnsupported && propertyStatus == kVTPropertyNotSupportedErr) else {
                VTCompressionSessionInvalidate(created)
                stopped = true
                setAcceptsCallbacks(false)
                throw IPadSourceH264EncoderError.session(propertyStatus)
            }
        }

        let prepareStatus = VTCompressionSessionPrepareToEncodeFrames(created)
        guard prepareStatus == noErr else {
            VTCompressionSessionInvalidate(created)
            stopped = true
            setAcceptsCallbacks(false)
            throw IPadSourceH264EncoderError.prepare(prepareStatus)
        }
        session = created
    }

    private func encodeOnQueue(
        pixelBuffer: CVPixelBuffer,
        presentationTimeStamp: CMTime,
        duration: CMTime,
        forceKeyframe: Bool
    ) {
        guard !stopped, let session else {
            report(.failure(.notStarted))
            return
        }
        let actualWidth = CVPixelBufferGetWidth(pixelBuffer)
        let actualHeight = CVPixelBufferGetHeight(pixelBuffer)
        guard actualWidth == Int(width), actualHeight == Int(height) else {
            report(.failure(.pixelBufferDimensions(
                expectedWidth: Int(width),
                expectedHeight: Int(height),
                actualWidth: actualWidth,
                actualHeight: actualHeight
            )))
            return
        }
        let shouldForceKeyframe = forceKeyframe || forceNextKeyframe
        forceNextKeyframe = false
        let frameProperties: CFDictionary? = shouldForceKeyframe
            ? [kVTEncodeFrameOptionKey_ForceKeyFrame: kCFBooleanTrue] as CFDictionary
            : nil
        let status = VTCompressionSessionEncodeFrame(
            session,
            imageBuffer: pixelBuffer,
            presentationTimeStamp: presentationTimeStamp,
            duration: duration,
            frameProperties: frameProperties,
            infoFlagsOut: nil
        ) { [weak self] status, infoFlags, sampleBuffer in
            guard let self else { return }
            let sampleBufferBox = sampleBuffer.map(SampleBufferBox.init)
            self.callbackQueue.async { [weak self] in
                self?.handleEncodedFrame(
                    status: status,
                    infoFlags: infoFlags,
                    sampleBuffer: sampleBufferBox
                )
            }
        }
        if status != noErr {
            report(.failure(.encode(status)))
        }
    }

    private func handleEncodedFrame(
        status: OSStatus,
        infoFlags: VTEncodeInfoFlags,
        sampleBuffer: SampleBufferBox?
    ) {
        guard isAcceptingCallbacks() else { return }
        if infoFlags.contains(.frameDropped) {
            reportOnCallbackQueue(.failure(.frameDropped))
            return
        }
        guard status == noErr else {
            reportOnCallbackQueue(.failure(.encode(status)))
            return
        }
        guard let sampleBuffer else {
            reportOnCallbackQueue(.failure(.malformedOutput))
            return
        }
        do {
            reportOnCallbackQueue(.success(try makeEncodedUnit(sampleBuffer.value)))
        } catch {
            reportOnCallbackQueue(.failure(.malformedOutput))
        }
    }

    private func stopOnQueue() {
        guard !stopped || session != nil else { return }
        stopped = true
        forceNextKeyframe = false
        setAcceptsCallbacks(false)
        guard let session else { return }
        VTCompressionSessionCompleteFrames(session, untilPresentationTimeStamp: .invalid)
        VTCompressionSessionInvalidate(session)
        self.session = nil
    }

    private func report(_ result: Result<IPadSourceEncodedUnit, IPadSourceH264EncoderError>) {
        callbackQueue.async { [weak self] in
            self?.reportOnCallbackQueue(result)
        }
    }

    private func reportOnCallbackQueue(
        _ result: Result<IPadSourceEncodedUnit, IPadSourceH264EncoderError>
    ) {
        handlerLock.lock()
        let handler = outputHandler
        handlerLock.unlock()
        handler?(result)
    }

    private func setAcceptsCallbacks(_ value: Bool) {
        stateLock.lock()
        acceptsCallbacks = value
        stateLock.unlock()
    }

    private func isAcceptingCallbacks() -> Bool {
        stateLock.lock()
        let value = acceptsCallbacks
        stateLock.unlock()
        return value
    }

    private func makeEncodedUnit(_ sampleBuffer: CMSampleBuffer) throws -> IPadSourceEncodedUnit {
        guard let blockBuffer = CMSampleBufferGetDataBuffer(sampleBuffer) else {
            throw IPadSourceH264EncoderError.malformedOutput
        }
        let totalLength = CMBlockBufferGetDataLength(blockBuffer)
        guard totalLength > 0 else { throw IPadSourceH264EncoderError.malformedOutput }
        let avcc: Data
        var dataPointer: UnsafeMutablePointer<Int8>?
        var contiguousLength = 0
        let pointerStatus = CMBlockBufferGetDataPointer(
            blockBuffer,
            atOffset: 0,
            lengthAtOffsetOut: &contiguousLength,
            totalLengthOut: nil,
            dataPointerOut: &dataPointer
        )
        if pointerStatus == noErr, let dataPointer, contiguousLength >= totalLength {
            avcc = Data(bytes: dataPointer, count: totalLength)
        } else {
            var bytes = [UInt8](repeating: 0, count: totalLength)
            let copyStatus = bytes.withUnsafeMutableBytes { rawBuffer in
                CMBlockBufferCopyDataBytes(
                    blockBuffer,
                    atOffset: 0,
                    dataLength: totalLength,
                    destination: rawBuffer.baseAddress!
                )
            }
            guard copyStatus == noErr else { throw IPadSourceH264EncoderError.malformedOutput }
            avcc = Data(bytes)
        }

        let format = CMSampleBufferGetFormatDescription(sampleBuffer)
        let nalLengthFieldBytes = format.map(Self.nalLengthFieldBytes) ?? 4
        let converted = try Self.convertAVCCToAnnexB(
            avcc,
            nalLengthFieldBytes: nalLengthFieldBytes
        )
        let sampleIsKeyframe = Self.sampleIsKeyframe(sampleBuffer)
        if let sampleIsKeyframe, sampleIsKeyframe != converted.containsIDR {
            throw IPadSourceH264EncoderError.malformedOutput
        }

        var output = Data()
        if converted.containsIDR, let format {
            try Self.appendParameterSets(from: format, to: &output)
        }
        output.append(converted.annexB)
        return IPadSourceEncodedUnit(
            accessUnit: output,
            presentationTimeStamp: CMSampleBufferGetPresentationTimeStamp(sampleBuffer),
            duration: CMSampleBufferGetDuration(sampleBuffer),
            isKeyframe: converted.containsIDR,
            captureTimeMS: IPadSourceSampleTimestamp.captureTimeMS(
                CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
            )
        )
    }

    private static func nalLengthFieldBytes(_ format: CMFormatDescription) -> Int {
        var length: Int32 = 4
        _ = CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
            format,
            parameterSetIndex: 0,
            parameterSetPointerOut: nil,
            parameterSetSizeOut: nil,
            parameterSetCountOut: nil,
            nalUnitHeaderLengthOut: &length
        )
        return (1...4).contains(Int(length)) ? Int(length) : 4
    }

    private static func sampleIsKeyframe(_ sampleBuffer: CMSampleBuffer) -> Bool? {
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(
            sampleBuffer,
            createIfNecessary: false
        ) as? [[CFString: Any]],
        let value = attachments.first?[kCMSampleAttachmentKey_NotSync] else {
            return nil
        }
        if let value = value as? Bool { return !value }
        if let value = value as? NSNumber { return !value.boolValue }
        return nil
    }

    private static func convertAVCCToAnnexB(
        _ avcc: Data,
        nalLengthFieldBytes: Int
    ) throws -> (annexB: Data, containsIDR: Bool) {
        guard (1...4).contains(nalLengthFieldBytes), !avcc.isEmpty else {
            throw IPadSourceH264EncoderError.malformedOutput
        }
        let bytes = [UInt8](avcc)
        var offset = 0
        var containsIDR = false
        var annexB = Data()
        while offset < bytes.count {
            guard bytes.count - offset >= nalLengthFieldBytes else {
                throw IPadSourceH264EncoderError.malformedOutput
            }
            var length = 0
            for index in 0..<nalLengthFieldBytes {
                length = (length << 8) | Int(bytes[offset + index])
            }
            offset += nalLengthFieldBytes
            guard length > 0, length <= bytes.count - offset else {
                throw IPadSourceH264EncoderError.malformedOutput
            }
            containsIDR = containsIDR || (bytes[offset] & 0x1f) == 5
            annexB.append(contentsOf: startCode)
            annexB.append(contentsOf: bytes[offset..<offset + length])
            offset += length
        }
        guard offset == bytes.count, !annexB.isEmpty else {
            throw IPadSourceH264EncoderError.malformedOutput
        }
        return (annexB, containsIDR)
    }

    private static func appendParameterSets(
        from format: CMFormatDescription,
        to output: inout Data
    ) throws {
        var count = 0
        var length: Int32 = 4
        let status = CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
            format,
            parameterSetIndex: 0,
            parameterSetPointerOut: nil,
            parameterSetSizeOut: nil,
            parameterSetCountOut: &count,
            nalUnitHeaderLengthOut: &length
        )
        guard status == noErr, count >= 2 else {
            throw IPadSourceH264EncoderError.malformedOutput
        }
        for index in 0..<count {
            var pointer: UnsafePointer<UInt8>?
            var size = 0
            let parameterStatus = CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
                format,
                parameterSetIndex: index,
                parameterSetPointerOut: &pointer,
                parameterSetSizeOut: &size,
                parameterSetCountOut: nil,
                nalUnitHeaderLengthOut: nil
            )
            guard parameterStatus == noErr, let pointer, size > 0 else {
                throw IPadSourceH264EncoderError.malformedOutput
            }
            output.append(contentsOf: startCode)
            output.append(pointer, count: size)
        }
    }
}
