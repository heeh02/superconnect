import Foundation
import CoreMedia

/// A bounded snapshot of the capture → encode stage. Times are measured with the
/// local monotonic clock, so they remain valid across wall-clock changes.
public struct ProducerMetrics: Equatable {
    public let queueAgeP50Ms: Double
    public let queueAgeP95Ms: Double
    public let queueAgeP99Ms: Double
    public let queueAgeMaxMs: Double
    public let encodeP50Ms: Double
    public let encodeP95Ms: Double
    public let encodeP99Ms: Double
    public let encodeMaxMs: Double
    public let droppedBeforeEncode: UInt64
    public let droppedByEncoder: UInt64
    /// FR120 experiment matrix: of `droppedByEncoder`, how many were REAL source frames vs idle
    /// heartbeat resends. A high real-drop rate at 120 Hz capture is the signal that the encoder —
    /// not the coalescing policy — is the throughput ceiling.
    public let droppedRealByEncoder: UInt64
    public let droppedSyntheticByEncoder: UInt64
    public let encodeInFlight: Int
    /// Seconds since ScreenCaptureKit last delivered a REAL frame (vs a heartbeat resend). A large
    /// value while the user is actively changing content = the capture stream silently stalled.
    public let lastRealFrameAgeSec: Double
}

extension Producer {
    /// Current bounded latency distribution. This is intentionally a snapshot, not an unbounded event log.
    public func metricsSnapshot() -> ProducerMetrics {
        encodeQueue.sync {
            let queue = Self.summary(queueAgeSamplesNs)
            let encode = Self.summary(encodeSamplesNs)
            let realAgeSec = lastRealFrameNs == 0 ? 0
                : Double(Self.now() &- lastRealFrameNs) / 1_000_000_000.0
            return ProducerMetrics(
                queueAgeP50Ms: queue.p50, queueAgeP95Ms: queue.p95, queueAgeP99Ms: queue.p99,
                queueAgeMaxMs: queue.max,
                encodeP50Ms: encode.p50, encodeP95Ms: encode.p95, encodeP99Ms: encode.p99,
                encodeMaxMs: encode.max,
                droppedBeforeEncode: droppedBeforeEncode,
                droppedByEncoder: droppedByEncoder,
                droppedRealByEncoder: droppedRealByEncoder,
                droppedSyntheticByEncoder: droppedSyntheticByEncoder,
                encodeInFlight: encoding ? 1 : 0,
                lastRealFrameAgeSec: realAgeSec
            )
        }
    }

    static func record(_ value: UInt64, in samples: inout [UInt64], limit: Int) {
        if samples.count >= limit {
            samples.removeFirst(samples.count - limit + 1)
        }
        samples.append(value)
    }

    static func summary(_ values: [UInt64]) -> (p50: Double, p95: Double, p99: Double, max: Double) {
        guard !values.isEmpty else { return (0, 0, 0, 0) }
        let sorted = values.sorted()
        func percentile(_ p: Double) -> Double {
            let i = min(sorted.count - 1, max(0, Int((Double(sorted.count - 1) * p).rounded(.up))))
            return Double(sorted[i]) / 1_000_000.0
        }
        return (percentile(0.50), percentile(0.95), percentile(0.99),
                Double(sorted.last ?? 0) / 1_000_000.0)
    }

    static func now() -> UInt64 { DispatchTime.now().uptimeNanoseconds }

    /// Host-time-clock seconds — the same clock family ScreenCaptureKit uses for its frame PTS
    /// (CMClockGetHostTimeClock), used to stamp heartbeat resends whose CapturedFrame has no real PTS.
    static func hostClockSeconds() -> Double {
        CMTimeGetSeconds(CMClockGetTime(CMClockGetHostTimeClock()))
    }
}
