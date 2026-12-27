import Foundation

extension Session {
    /// Each call queues one reliable message. TCP admission is synchronous, while completion
    /// belongs to the transport and can arrive after any number of later admissions.
    package func sendReliableVideo(
        _ payload: Data,
        isKeyframe: Bool,
        recovery: ReliableVideoRecovery? = nil,
        localCompletion: ((TransportLocalSendOutcome) -> Void)?
    ) {
        guard let driver = rustSession else { localCompletion?(.failed); return }
        let controls: [Data]
        if let recovery {
            guard isKeyframe, let prefix = recovery.controlPayloads() else {
                localCompletion?(.failed)
                return
            }
            controls = prefix
        } else {
            controls = []
        }
        let terminal = localCompletion.map { AdmissionTerminal($0) }
        let admitted = driver.withOutboundAdmission {
            var parts: [Data] = []
            for control in controls {
                guard let frame = driver.frameOutbound(
                    channel: Channel.control.rawValue, flags: 0, payload: control
                ) else { return false }
                parts.append(frame)
            }
            guard let video = driver.frameOutbound(
                channel: Channel.video.rawValue,
                flags: isKeyframe ? FrameFlags.keyframe.rawValue : 0,
                payload: payload
            ) else { return false }
            parts.append(video)
            transport.sendLogicalMessage(parts: parts, localCompletion: terminal?.receive)
            return true
        }
        if !admitted { terminal?.receive(.failed) }
        terminal?.leaveAdmission()
    }
}

/// Alternate transports can finish inline. Deliver the first terminal only after the driver
/// is released, and never call the media ledger or producer while holding this latch.
private final class AdmissionTerminal {
    private let lock = NSLock()
    private var completion: ((TransportLocalSendOutcome) -> Void)?
    private var outcome: TransportLocalSendOutcome?
    private var released = false

    init(_ completion: @escaping (TransportLocalSendOutcome) -> Void) {
        self.completion = completion
    }

    func receive(_ value: TransportLocalSendOutcome) { update(value) }
    func leaveAdmission() { update(nil) }

    private func update(_ value: TransportLocalSendOutcome?) {
        lock.lock()
        if let value {
            if outcome == nil { outcome = value }
        } else {
            released = true
        }
        guard released, let outcome, let completion else { lock.unlock(); return }
        self.completion = nil
        lock.unlock()
        completion(outcome)
    }
}
