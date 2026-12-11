import Foundation
import SuperconnectCore
import SuperconnectProducer

/// Owns reliable-video admission and `.contentProcessed` timing. Its epoch prevents an old
/// producer completion from releasing a new producer's budget.
final class HostReliableVideoGate: @unchecked Sendable {
    enum Completion: Equatable {
        case current(TransportLocalSendOutcome)
        case stale
    }

    struct Snapshot {
        let p50Ms: Double
        let p95Ms: Double
        let maxMs: Double
        let held: Bool
    }

    private let lock: NSLock
    private var pFrameEwmaBytes = 0.0
    private var inFlightBytes = 0
    private var epoch: UInt64 = 0
    private var submissions: [UInt64] = []
    private var samples: [UInt64] = []

    init(lock: NSLock) { self.lock = lock }

    func beginPipeline() {
        lock.lock()
        epoch &+= 1
        inFlightBytes = 0
        submissions = []
        samples = []
        pFrameEwmaBytes = 0
        lock.unlock()
    }

    func invalidate() {
        lock.lock()
        epoch &+= 1
        inFlightBytes = 0
        submissions = []
        lock.unlock()
    }

    func admits(optionalVideoActive: Bool) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return optionalVideoActive || inFlightBytes < budgetBytes
    }

    func write(
        _ accessUnit: EncodedAccessUnit,
        metadata: Data,
        writer: ReliableVideoFrameWriter,
        completion: @escaping (Completion) -> Void
    ) {
        lock.lock()
        let submittedEpoch = epoch
        inFlightBytes += accessUnit.data.count
        if !accessUnit.isKeyframe {
            pFrameEwmaBytes = pFrameEwmaBytes == 0
                ? Double(accessUnit.data.count)
                : pFrameEwmaBytes * 0.875 + Double(accessUnit.data.count) * 0.125
        }
        if submissions.count >= 512 { submissions.removeFirst() }
        submissions.append(DispatchTime.now().uptimeNanoseconds)
        lock.unlock()
        writer.write(accessUnit, metadata: metadata) { [weak self] outcome in
            guard let self else { return }
            self.lock.lock()
            let current = self.epoch == submittedEpoch
            if current {
                self.inFlightBytes = max(0, self.inFlightBytes - accessUnit.data.count)
                if !self.submissions.isEmpty {
                    let start = self.submissions.removeFirst()
                    Self.record(DispatchTime.now().uptimeNanoseconds &- start,
                                in: &self.samples, limit: 512)
                }
            }
            self.lock.unlock()
            completion(current ? .current(outcome) : .stale)
        }
    }

    func snapshot(optionalVideoActive: Bool) -> Snapshot {
        lock.lock()
        let values = samples
        let held = !optionalVideoActive && inFlightBytes >= budgetBytes
        lock.unlock()
        let summary = Self.summaryMs(values)
        return Snapshot(p50Ms: summary.p50, p95Ms: summary.p95, maxMs: summary.max, held: held)
    }

    private var budgetBytes: Int {
        max(48_000, min(1_000_000, Int(pFrameEwmaBytes * 1.5)))
    }

    private static func record(_ value: UInt64, in samples: inout [UInt64], limit: Int) {
        if samples.count >= limit { samples.removeFirst(samples.count - limit + 1) }
        samples.append(value)
    }

    private static func summaryMs(_ values: [UInt64]) -> (p50: Double, p95: Double, max: Double) {
        guard !values.isEmpty else { return (0, 0, 0) }
        let sorted = values.sorted()
        func percentile(_ p: Double) -> Double {
            let index = min(sorted.count - 1,
                            max(0, Int((Double(sorted.count - 1) * p).rounded(.up))))
            return Double(sorted[index]) / 1_000_000.0
        }
        return (percentile(0.50), percentile(0.95),
                Double(sorted.last ?? 0) / 1_000_000.0)
    }
}
