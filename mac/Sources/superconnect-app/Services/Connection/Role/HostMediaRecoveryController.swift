import Foundation
import SuperconnectCore

/// Queue-confined effect driver for ScMediaRecovery. It owns no encoder, transport or timer; those
/// platform effects remain explicit hooks on HostMediaRouter's lifecycle queue.
final class HostMediaRecoveryController {
    struct Hooks {
        let pauseAuxiliary: (UInt64, UInt64) -> Void
        let requestReliableAnchor: (UInt64, UInt64, UInt32) -> Void
        let submitReliableAnchor: (PortableRecoveryIdentity) -> Void
        let armTimeout: (UInt64, UInt64, UInt64, UInt32) -> Void
        let cancelTimeout: (UInt64) -> Void
        let resumeAuxiliary: (PortableRecoveryIdentity) -> Void
        let fallbackReliable: (PortableMediaRecoveryFallback) -> Void
        let recovered: (PortableRecoveryIdentity) -> Void
        let failedClosed: (String) -> Void
    }

    private var runtime: PortableMediaRecoveryRuntime?
    private var hooks: Hooks?

    static var isAvailable: Bool { PortableMediaRecoveryRuntime.hasActiveABI }
    func configure(_ hooks: Hooks) { self.hooks = hooks }

    func begin(generation: UInt64) -> Bool {
        do {
            runtime = try PortableMediaRecoveryRuntime(
                generation: generation, maxAttempts: 3,
                firstRecoveryID: 1, firstTimerID: 1)
            return true
        } catch {
            runtime = nil
            hooks?.failedClosed("media recovery initialization failed: \(error)")
            return false
        }
    }

    func end() { runtime = nil }
    func lossDetected(generation: UInt64) { apply(.lossDetected(generation: generation)) }
    func anchorPrepared(_ identity: PortableRecoveryIdentity) { apply(.anchorPrepared(identity)) }
    func localSubmitted(_ identity: PortableRecoveryIdentity) { apply(.localSubmitted(identity)) }
    func receiverAccepted(_ identity: PortableRecoveryIdentity) { apply(.receiverAccepted(identity)) }
    func receiverOutput(_ identity: PortableRecoveryIdentity) { apply(.receiverOutput(identity)) }
    func timeout(generation: UInt64, recoveryID: UInt64, timerID: UInt64) {
        apply(.timeout(generation: generation, recoveryID: recoveryID, timerID: timerID))
    }
    func routeUnavailable(generation: UInt64) { apply(.routeUnavailable(generation)) }

    func snapshot() -> PortableMediaRecoverySnapshot? { try? runtime?.snapshot() }

    private func apply(_ event: PortableMediaRecoveryEvent) {
        guard let runtime else { return }
        do { execute(try runtime.apply(event)) }
        catch { hooks?.failedClosed("media recovery reducer failed: \(error)") }
    }

    private func execute(_ effects: [PortableMediaRecoveryEffect]) {
        guard let hooks else { return }
        for effect in effects {
            switch effect {
            case .pauseAuxiliary(let generation, let recoveryID):
                hooks.pauseAuxiliary(generation, recoveryID)
            case .requestReliableAnchor(let generation, let recoveryID, let attempt):
                hooks.requestReliableAnchor(generation, recoveryID, attempt)
            case .submitReliableAnchor(let identity):
                hooks.submitReliableAnchor(identity)
            case .armTimeout(let generation, let recoveryID, let timerID, let attempt):
                hooks.armTimeout(generation, recoveryID, timerID, attempt)
            case .cancelTimeout(_, _, let timerID):
                hooks.cancelTimeout(timerID)
            case .resumeAuxiliary(let identity):
                hooks.resumeAuxiliary(identity)
            case .fallbackReliable(_, _, let reason):
                hooks.fallbackReliable(reason)
            case .notifyRecovered(let identity):
                hooks.recovered(identity)
            }
        }
    }
}

@_cdecl("sc_mac_media_recovery_driver_active_marker")
@inline(never)
public func macMediaRecoveryDriverActiveMarker() -> UInt32 {
    HostMediaRecoveryController.isAvailable ? 1 : 0
}

func hostMediaRecoveryRuntimeAvailable() -> Bool {
    macMediaRecoveryDriverActiveMarker() == 1
}
