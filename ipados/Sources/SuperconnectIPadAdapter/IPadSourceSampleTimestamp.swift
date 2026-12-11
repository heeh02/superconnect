import CoreMedia

enum IPadSourceSampleTimestamp {
    static func captureTimeMS(_ time: CMTime) -> UInt32? {
        guard time.isValid, time.isNumeric else { return nil }
        let milliseconds = CMTimeGetSeconds(time) * 1_000
        guard milliseconds.isFinite, milliseconds >= 0,
              milliseconds <= Double(UInt32.max) else { return nil }
        return UInt32(milliseconds.rounded(.down))
    }
}
