import CoreVideo
import Foundation

/// Deterministic 56x40 binary grid with three finder marks. Each of the 512 payload bits is placed
/// three times in separated regions; the payload CRC rejects uncorrectable codec/camera corruption.
enum OpticalWatermarkPixelGrid {
    static let columns = 56
    static let rows = 40
    static let payloadBitCount = OpticalWatermarkBinaryCodec.encodedByteCount * 8
    static let copiesPerBit = 3
    static let blackLuma: UInt8 = 16
    static let whiteLuma: UInt8 = 235
    static let neutralChroma: UInt8 = 128

    struct Layout {
        let scale: Int
        let originX: Int
        let originY: Int
    }

    static func layout(width: Int, height: Int) -> Layout? {
        let scale = min(12, width / (columns + 4), height / (rows + 4))
        guard scale >= 4 else { return nil }
        return Layout(scale: scale, originX: scale * 2, originY: scale * 2)
    }

    static let dataPositions: [(x: Int, y: Int)] = {
        var positions: [(Int, Int)] = []
        for y in 2..<(rows - 2) {
            for x in 2..<(columns - 2) where !isFinderReserve(x: x, y: y) {
                positions.append((x, y))
            }
        }
        precondition(positions.count >= payloadBitCount * copiesPerBit)
        return positions
    }()

    static func matrix(for payload: OpticalWatermarkPayload) -> [Bool] {
        var matrix = Array(repeating: false, count: columns * rows)
        setFinder(originX: 2, originY: 2, in: &matrix)
        setFinder(originX: columns - 10, originY: 2, in: &matrix)
        setFinder(originX: 2, originY: rows - 10, in: &matrix)

        let bytes = OpticalWatermarkBinaryCodec.encode(payload)
        for bitIndex in 0..<payloadBitCount {
            let byte = bytes[bitIndex / 8]
            let black = ((byte >> UInt8(7 - (bitIndex % 8))) & 1) == 1
            for copy in 0..<copiesPerBit {
                let position = dataPositions[bitIndex + copy * payloadBitCount]
                matrix[position.y * columns + position.x] = black
            }
        }
        for index in (payloadBitCount * copiesPerBit)..<dataPositions.count {
            let position = dataPositions[index]
            matrix[position.y * columns + position.x] = (position.x + position.y) % 2 == 0
        }
        return matrix
    }

    static func finderMatches(_ sample: (Int, Int) -> Bool) -> Bool {
        let origins = [(2, 2), (columns - 10, 2), (2, rows - 10)]
        for origin in origins {
            var mismatches = 0
            for y in 0..<7 {
                for x in 0..<7 where sample(origin.0 + x, origin.1 + y) != finderValue(x: x, y: y) {
                    mismatches += 1
                }
            }
            guard mismatches <= 3 else { return false }
        }
        return true
    }

    private static func isFinderReserve(x: Int, y: Int) -> Bool {
        let origins = [(2, 2), (columns - 10, 2), (2, rows - 10)]
        return origins.contains { origin in
            x >= origin.0 && x < origin.0 + 8 && y >= origin.1 && y < origin.1 + 8
        }
    }

    private static func setFinder(originX: Int, originY: Int, in matrix: inout [Bool]) {
        for y in 0..<7 {
            for x in 0..<7 {
                matrix[(originY + y) * columns + originX + x] = finderValue(x: x, y: y)
            }
        }
    }

    private static func finderValue(x: Int, y: Int) -> Bool {
        x == 0 || x == 6 || y == 0 || y == 6
            || (x >= 2 && x <= 4 && y >= 2 && y <= 4)
    }
}

enum OpticalWatermarkPixelWriter {
    static func burn(_ payload: OpticalWatermarkPayload, into buffer: CVPixelBuffer) throws {
        let format = CVPixelBufferGetPixelFormatType(buffer)
        guard format == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange else {
            throw OpticalWatermarkError.unsupportedPixelFormat(format)
        }
        let width = CVPixelBufferGetWidth(buffer)
        let height = CVPixelBufferGetHeight(buffer)
        guard let layout = OpticalWatermarkPixelGrid.layout(width: width, height: height) else {
            throw OpticalWatermarkError.frameTooSmall(width: width, height: height)
        }
        guard CVPixelBufferGetIOSurface(buffer) != nil,
              CVPixelBufferIsPlanar(buffer),
              CVPixelBufferGetPlaneCount(buffer) == 2,
              CVPixelBufferGetWidthOfPlane(buffer, 0) == width,
              CVPixelBufferGetHeightOfPlane(buffer, 0) == height,
              CVPixelBufferGetWidthOfPlane(buffer, 1) == width / 2,
              CVPixelBufferGetHeightOfPlane(buffer, 1) == height / 2,
              CVPixelBufferGetBytesPerRowOfPlane(buffer, 0) >= width,
              CVPixelBufferGetBytesPerRowOfPlane(buffer, 1) >= width else {
            throw OpticalWatermarkError.unsupportedPixelLayout
        }

        let lockStatus = CVPixelBufferLockBaseAddress(buffer, [])
        guard lockStatus == kCVReturnSuccess else {
            throw OpticalWatermarkError.pixelBufferLockFailed(lockStatus)
        }
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let luma = CVPixelBufferGetBaseAddressOfPlane(buffer, 0),
              let chroma = CVPixelBufferGetBaseAddressOfPlane(buffer, 1) else {
            throw OpticalWatermarkError.unsupportedPixelLayout
        }

        let scale = layout.scale
        let pixelWidth = OpticalWatermarkPixelGrid.columns * scale
        let pixelHeight = OpticalWatermarkPixelGrid.rows * scale
        neutralizeChroma(
            chroma,
            bytesPerRow: CVPixelBufferGetBytesPerRowOfPlane(buffer, 1),
            x: layout.originX / 2,
            y: layout.originY / 2,
            width: pixelWidth / 2,
            height: pixelHeight / 2
        )
        let matrix = OpticalWatermarkPixelGrid.matrix(for: payload)
        let bytesPerRow = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
        for moduleY in 0..<OpticalWatermarkPixelGrid.rows {
            for moduleX in 0..<OpticalWatermarkPixelGrid.columns {
                let value = matrix[moduleY * OpticalWatermarkPixelGrid.columns + moduleX]
                    ? OpticalWatermarkPixelGrid.blackLuma : OpticalWatermarkPixelGrid.whiteLuma
                fillLumaModule(
                    luma,
                    bytesPerRow: bytesPerRow,
                    x: layout.originX + moduleX * scale,
                    y: layout.originY + moduleY * scale,
                    scale: scale,
                    value: value
                )
            }
        }
    }

    private static func fillLumaModule(
        _ base: UnsafeMutableRawPointer,
        bytesPerRow: Int,
        x: Int,
        y: Int,
        scale: Int,
        value: UInt8
    ) {
        for row in 0..<scale {
            memset(base.advanced(by: (y + row) * bytesPerRow + x), Int32(value), scale)
        }
    }

    private static func neutralizeChroma(
        _ base: UnsafeMutableRawPointer,
        bytesPerRow: Int,
        x: Int,
        y: Int,
        width: Int,
        height: Int
    ) {
        for row in 0..<height {
            memset(
                base.advanced(by: (y + row) * bytesPerRow + x * 2),
                Int32(OpticalWatermarkPixelGrid.neutralChroma),
                width * 2
            )
        }
    }
}

/// Read-only decoder for the exact pre-encode pixel grid. Camera footage still needs an external
/// finder/perspective observer; this type proves the bytes written to the encoder are recoverable.
public enum OpticalWatermarkPixelObserver {
    public static func decode(from buffer: CVPixelBuffer) -> OpticalWatermarkPayload? {
        let format = CVPixelBufferGetPixelFormatType(buffer)
        guard (format == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
                || format == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange),
              CVPixelBufferIsPlanar(buffer),
              CVPixelBufferGetPlaneCount(buffer) == 2,
              let layout = OpticalWatermarkPixelGrid.layout(
                  width: CVPixelBufferGetWidth(buffer),
                  height: CVPixelBufferGetHeight(buffer)
              ),
              CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else {
            return nil
        }
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let luma = CVPixelBufferGetBaseAddressOfPlane(buffer, 0) else { return nil }
        let bytesPerRow = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
        let sample: (Int, Int) -> Bool = { moduleX, moduleY in
            sampleBlack(
                luma,
                bytesPerRow: bytesPerRow,
                x: layout.originX + moduleX * layout.scale,
                y: layout.originY + moduleY * layout.scale,
                scale: layout.scale
            )
        }
        guard OpticalWatermarkPixelGrid.finderMatches(sample) else { return nil }

        var bytes = Array(repeating: UInt8(0), count: OpticalWatermarkBinaryCodec.encodedByteCount)
        for bitIndex in 0..<OpticalWatermarkPixelGrid.payloadBitCount {
            var blackCopies = 0
            for copy in 0..<OpticalWatermarkPixelGrid.copiesPerBit {
                let position = OpticalWatermarkPixelGrid.dataPositions[
                    bitIndex + copy * OpticalWatermarkPixelGrid.payloadBitCount
                ]
                if sample(position.x, position.y) { blackCopies += 1 }
            }
            if blackCopies >= 2 {
                bytes[bitIndex / 8] |= 1 << UInt8(7 - bitIndex % 8)
            }
        }
        return OpticalWatermarkBinaryCodec.decode(bytes)
    }

    static func corruptPayloadBitForTesting(_ bitIndex: Int, copies: Int, in buffer: CVPixelBuffer) {
        guard (0..<OpticalWatermarkPixelGrid.payloadBitCount).contains(bitIndex),
              let layout = OpticalWatermarkPixelGrid.layout(
                  width: CVPixelBufferGetWidth(buffer), height: CVPixelBufferGetHeight(buffer)),
              CVPixelBufferLockBaseAddress(buffer, []) == kCVReturnSuccess else { return }
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let luma = CVPixelBufferGetBaseAddressOfPlane(buffer, 0) else { return }
        let bytesPerRow = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
        for copy in 0..<min(copies, OpticalWatermarkPixelGrid.copiesPerBit) {
            let position = OpticalWatermarkPixelGrid.dataPositions[
                bitIndex + copy * OpticalWatermarkPixelGrid.payloadBitCount
            ]
            let x = layout.originX + position.x * layout.scale
            let y = layout.originY + position.y * layout.scale
            let black = sampleBlack(
                luma, bytesPerRow: bytesPerRow, x: x, y: y, scale: layout.scale)
            let value = black ? OpticalWatermarkPixelGrid.whiteLuma : OpticalWatermarkPixelGrid.blackLuma
            for row in 0..<layout.scale {
                memset(luma.advanced(by: (y + row) * bytesPerRow + x), Int32(value), layout.scale)
            }
        }
    }

    private static func sampleBlack(
        _ base: UnsafeMutableRawPointer,
        bytesPerRow: Int,
        x: Int,
        y: Int,
        scale: Int
    ) -> Bool {
        let inset = max(1, scale / 4)
        let sampleSize = max(1, scale - inset * 2)
        var total = 0
        var count = 0
        for row in 0..<sampleSize {
            let pointer = base.advanced(by: (y + inset + row) * bytesPerRow + x + inset)
                .assumingMemoryBound(to: UInt8.self)
            for column in 0..<sampleSize {
                total += Int(pointer[column])
                count += 1
            }
        }
        return total / max(1, count) < 126
    }
}
