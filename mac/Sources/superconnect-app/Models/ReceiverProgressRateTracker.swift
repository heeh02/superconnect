import Foundation
import SuperconnectCore

struct ReceiverProgressRates: Equatable {
    var receiverCompleteFPS = 0
    var decoderSubmitFPS = 0
    var decoderOutputFPS = 0
    var renderCalledFPS = 0
}

/// Converts cumulative receiver facts into per-stage rates without crossing lifecycle generations.
/// Owned by HostConnection.lifeQ; it has no timer, transport or UI side effects.
struct ReceiverProgressRateTracker {
    private var previous: ReceiverProgress?
    private var previousAtNanoseconds: UInt64 = 0

    mutating func reset() {
        previous = nil
        previousAtNanoseconds = 0
    }

    mutating func consume(
        _ current: ReceiverProgress,
        atNanoseconds now: UInt64
    ) -> ReceiverProgressRates {
        defer {
            previous = current
            previousAtNanoseconds = now
        }
        guard let previous,
              now > previousAtNanoseconds,
              current.sessionGeneration == previous.sessionGeneration
        else { return ReceiverProgressRates() }

        let elapsed = Double(now - previousAtNanoseconds) / 1_000_000_000.0
        guard elapsed > 0 else { return ReceiverProgressRates() }
        var rates = ReceiverProgressRates()
        rates.receiverCompleteFPS = Self.rate(
            current.receiverComplete, previous.receiverComplete, elapsed: elapsed)

        if current.decoderGeneration == previous.decoderGeneration {
            rates.decoderSubmitFPS = Self.rate(
                current.decoderSubmitted, previous.decoderSubmitted, elapsed: elapsed)
            rates.decoderOutputFPS = Self.rate(
                current.decoderOutput, previous.decoderOutput, elapsed: elapsed)
            rates.renderCalledFPS = Self.rate(
                current.renderCalled, previous.renderCalled, elapsed: elapsed)
        }
        return rates
    }

    private static func rate(_ current: UInt64, _ previous: UInt64, elapsed: Double) -> Int {
        guard current >= previous else { return 0 }
        let value = Double(current - previous) / elapsed
        guard value.isFinite, value >= 0, value <= Double(Int.max) else { return 0 }
        return Int(value.rounded())
    }
}
