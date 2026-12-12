import CoreGraphics
import Foundation
import SuperconnectCore
import SuperconnectProducer

struct HostSourcePipelineContext {
    let media: HostMediaSessionContext
    let projectionIntent: ProjectionIntent

    var activeInputPolicy: InputPolicy {
        media.session.allowsRemoteInput ? projectionIntent.inputPolicy : .viewOnly
    }
}

/// Owns display topology, capture-source lifetime and the platform input target. Encoded-frame
/// routing is delegated to the owned media router; no connection state is exposed for extensions.
final class HostSourcePipeline: @unchecked Sendable {
    struct Hooks {
        let isCurrentGeneration: (Int) -> Bool
        let retry: (Int) -> Void
        let connected: () -> Void
        let state: (ConnectionState) -> Void
        let primaryDisplay: (PrimaryDisplayActivationState) -> Void
        let diag: (String) -> Void
        let opticalEvidenceTerminal: (String) -> Void
    }

    private let lifeQ: DispatchQueue
    private let sourceConfiguration: MacSourceConfigurationResolver
    private let remoteInput = MacRemoteInputDriver()
    private let primaryDisplayDriver: OptionalPrimaryDisplayDriver
    private let displayGraphParticipant: DisplayGraphMutationCoordinator.Participant
    private let resourceDrainBarrier: HostResourceDrainBarrier
    private let mediaRouter: HostMediaRouter
    private var hooks: Hooks?
    private var virtualDisplay: VirtualDisplay?
    private var captureSource: DisplayCaptureSource?
    private var primaryDisplayEnabled = false

    init(
        lifeQ: DispatchQueue,
        frameLock: NSLock,
        sourceConfiguration: MacSourceConfigurationResolver,
        telemetry: HostTelemetryRuntime,
        primaryDisplayDriver: OptionalPrimaryDisplayDriver,
        displayGraphParticipant: DisplayGraphMutationCoordinator.Participant,
        resourceDrainBarrier: HostResourceDrainBarrier
    ) {
        self.lifeQ = lifeQ
        self.sourceConfiguration = sourceConfiguration
        self.primaryDisplayDriver = primaryDisplayDriver
        self.displayGraphParticipant = displayGraphParticipant
        self.resourceDrainBarrier = resourceDrainBarrier
        self.mediaRouter = HostMediaRouter(
            lifeQ: lifeQ, frameLock: frameLock,
            sourceConfiguration: sourceConfiguration, telemetry: telemetry)
    }

    func configure(hooks: Hooks) {
        self.hooks = hooks
        mediaRouter.configure(hooks: HostMediaRouter.Hooks(
            isCurrentGeneration: hooks.isCurrentGeneration,
            retry: hooks.retry,
            connected: hooks.connected,
            diag: hooks.diag,
            opticalEvidenceTerminal: hooks.opticalEvidenceTerminal))
    }

    var hasPendingPrimaryDisplayRestore: Bool { primaryDisplayDriver.hasPendingRestore }

    func beginSession() { mediaRouter.beginSession() }

    func build(_ context: HostSourcePipelineContext, caps: [String: Any]?) {
        guard hooks?.isCurrentGeneration(context.media.generation) == true else { return }
        if context.projectionIntent.mode == .mirror {
            guard virtualDisplay != nil else {
                runUnderResourceBarrier { [weak self] done in
                    self?.buildAuthorized(context, caps: caps)
                    done()
                }
                return
            }
            requestBuildMutation(context, caps: caps, kind: .reconfigure)
            return
        }
        if let display = virtualDisplay {
            let config = displayConfiguration(context, caps: caps)
            let mode = display.modeInfo()
            if mode.pointW == config.pointWidth, mode.pointH == config.pointHeight {
                runUnderResourceBarrier { [weak self] done in
                    self?.buildAuthorized(context, caps: caps)
                    done()
                }
            } else {
                requestBuildMutation(context, caps: caps, kind: .reconfigure)
            }
        } else {
            requestBuildMutation(context, caps: caps, kind: .create)
        }
    }

    private func requestBuildMutation(
        _ context: HostSourcePipelineContext,
        caps: [String: Any]?,
        kind: DisplayGraphMutationKind
    ) {
        displayGraphParticipant.request(
            kind,
            operation: { [weak self] graphDone in
                guard let self else { graphDone(); return }
                self.runUnderResourceBarrier { [weak self] transactionDone in
                    guard let self else { graphDone(); transactionDone(); return }
                    guard self.hooks?.isCurrentGeneration(context.media.generation) == true else {
                        graphDone(); transactionDone(); return
                    }
                    let needsReplacement = self.requiresGraphMutation(context, caps: caps)
                    let retainedDisplay = needsReplacement ? self.virtualDisplay : nil
                    if needsReplacement {
                        self.virtualDisplay = nil
                        self.captureSource = nil
                    }
                    self.buildAuthorized(context, caps: caps)
                    withExtendedLifetime(retainedDisplay) {}
                    graphDone()
                    transactionDone()
                }
            }
        )
    }

    private func requiresGraphMutation(
        _ context: HostSourcePipelineContext,
        caps: [String: Any]?
    ) -> Bool {
        if context.projectionIntent.mode == .mirror { return virtualDisplay != nil }
        guard let display = virtualDisplay else { return true }
        let config = displayConfiguration(context, caps: caps)
        let mode = display.modeInfo()
        return mode.pointW != config.pointWidth || mode.pointH != config.pointHeight
    }

    private func runUnderResourceBarrier(
        _ operation: @escaping (@escaping () -> Void) -> Void
    ) {
        resourceDrainBarrier.enqueue(
            dispatch: { [lifeQ] work in lifeQ.async(execute: work) },
            operation: operation
        )
    }

    private func buildAuthorized(_ context: HostSourcePipelineContext, caps: [String: Any]?) {
        guard hooks?.isCurrentGeneration(context.media.generation) == true else { return }
        if primaryDisplayDriver.requiresRestorationRepair {
            if let lease = context.media.opticalEvidenceSessionLease {
                _ = lease.terminateForDisallowedTransition(.reconfigure)
                hooks?.opticalEvidenceTerminal("primary-restore-repair")
                return
            }
            // Repair is owned by the process-global graph/topology coordinator. Building a session
            // here must neither bypass that authority nor confuse a normal active lease with damage.
            hooks?.diag("buildPipeline blocked: primary-display restoration requires coordinator retry")
            return
        }
        let useOptionalVideo = mediaRouter.prepareOptionalVideo(context: context.media)
        if context.projectionIntent.mode == .mirror {
            hooks?.primaryDisplay(.inactive)
            buildMirror(context, caps: caps, useOptionalVideo: useOptionalVideo)
            return
        }
        var config = displayConfiguration(context, caps: caps)
        let display: VirtualDisplay
        let reusedDisplay: Bool
        if let existing = virtualDisplay {
            display = existing
            reusedDisplay = true
        } else {
            config.serial = DisplaySerial.allocate()
            display = VirtualDisplay(config)
            virtualDisplay = display
            reusedDisplay = false
        }
        captureSource = display
        remoteInput.install(
            displayID: display.displayID, policy: context.activeInputPolicy,
            generation: context.media.generation)
        let bounds = CGDisplayBounds(display.displayID)
        hooks?.diag("injector target display id=\(display.displayID) bounds=(\(Int(bounds.minX)),\(Int(bounds.minY))) \(Int(bounds.width))x\(Int(bounds.height))")
        if !reusedDisplay {
            // A graph replacement can carry a stale context captured before the coordinator restored
            // PRIMARY. Never promote from that value: only HostConnection's full session+graph commit
            // fence may call `setPrimaryDisplay(true)` after this mutation drains.
            primaryDisplayEnabled = false
            hooks?.primaryDisplay(.inactive)
        }
        hooks?.diag("buildPipeline \(config.pointWidth)x\(config.pointHeight) serial=\(config.serial) id=\(display.displayID) primary=\(primaryDisplayEnabled)")
        mediaRouter.buildProducer(
            source: display, caps: caps, context: context.media,
            useOptionalVideo: useOptionalVideo)
    }

    private func displayConfiguration(
        _ context: HostSourcePipelineContext,
        caps: [String: Any]?
    ) -> VirtualDisplayConfig {
        var config = sourceConfiguration.displayConfig(
            from: caps, lowLatency: mediaRouter.hasOptionalVideo,
            codec: sourceConfiguration.codec(from: caps))
        config.hdr = sourceConfiguration.hdrEnabled(from: caps)
        return config
    }

    private func buildMirror(
        _ context: HostSourcePipelineContext,
        caps: [String: Any]?,
        useOptionalVideo: Bool
    ) {
        do {
            guard let source = try OptionalMirrorDisplayDriver.currentMain() else {
                if let lease = context.media.opticalEvidenceSessionLease {
                    _ = lease.terminateForDisallowedTransition(.reconfigure)
                    hooks?.opticalEvidenceTerminal("mirror-source-unavailable")
                    return
                }
                hooks?.diag("mirror projection is unavailable in this product composition")
                hooks?.state(.failed(.connectionFailed))
                return
            }
            virtualDisplay = nil
            captureSource = source
            remoteInput.install(
                displayID: source.displayID, policy: context.activeInputPolicy,
                generation: context.media.generation)
            let bounds = source.bounds()
            hooks?.diag("buildPipeline mirror source=\(source.displayID) points=\(Int(bounds.width))x\(Int(bounds.height))")
            mediaRouter.buildProducer(
                source: source, caps: caps, context: context.media,
                useOptionalVideo: useOptionalVideo)
        } catch {
            hooks?.diag("mirror source unavailable: \(error.localizedDescription)")
            hooks?.state(.failed(.connectionFailed))
        }
    }

    func reconfigure(_ context: HostSourcePipelineContext, caps: [String: Any]?) {
        if let lease = context.media.opticalEvidenceSessionLease {
            _ = lease.terminateForDisallowedTransition(.reconfigure)
            hooks?.opticalEvidenceTerminal("reconfigure")
            return
        }
        guard hooks?.isCurrentGeneration(context.media.generation) == true,
              let display = virtualDisplay else {
            hooks?.diag("reconfigure skipped (gen=\(context.media.generation) hasVD=\(virtualDisplay != nil))")
            return
        }
        let config = sourceConfiguration.displayConfig(
            from: caps, lowLatency: mediaRouter.hasOptionalVideo,
            codec: sourceConfiguration.codec(from: caps))
        let mode = display.modeInfo()
        hooks?.diag("reconfigure new=\(config.pointWidth)x\(config.pointHeight) cur=\(mode.pointW)x\(mode.pointH)")
        guard mode.pointW != config.pointWidth || mode.pointH != config.pointHeight else {
            hooks?.diag("reconfigure no-change")
            return
        }
        hooks?.state(.connecting)
        displayGraphParticipant.request(
            .reconfigure,
            operation: { [weak self] graphDone in
                guard let self else { graphDone(); return }
                self.runUnderResourceBarrier { [weak self] transactionDone in
                    guard let self else { graphDone(); transactionDone(); return }
                    guard self.hooks?.isCurrentGeneration(context.media.generation) == true,
                          self.requiresGraphMutation(context, caps: caps) else {
                        graphDone(); transactionDone(); return
                    }
                    let producer = self.mediaRouter.detachProducer()
                    self.remoteInput.releaseAll(generation: context.media.generation)
                    HostResourceDrain.perform(
                        stop: { done in
                            guard let producer else { done(); return }
                            Task { await producer.stop(); done() }
                        },
                        afterStop: { Thread.sleep(forTimeInterval: 0.4) },
                        completionQueue: self.lifeQ
                    ) { [weak self] in
                        guard let self else { graphDone(); transactionDone(); return }
                        let retainedDisplay = self.virtualDisplay
                        self.virtualDisplay = nil
                        self.captureSource = nil
                        if self.hooks?.isCurrentGeneration(context.media.generation) == true {
                            self.buildAuthorized(context, caps: caps)
                        }
                        withExtendedLifetime(retainedDisplay) {}
                        graphDone()
                        transactionDone()
                    }
                }
            }
        )
    }

    /// Stops session-bound media/input while preserving the physical virtual display. Network
    /// recovery can then bind a fresh producer and input generation without mutating the global
    /// display graph or flashing a valid primary topology.
    func detachSessionMediaPreservingDisplay() -> Producer? {
        let producer = mediaRouter.endSession()
        remoteInput.reset()
        return producer
    }

    /// Restores the process-global primary lease before a terminal display destruction. A failed
    /// restore deliberately leaves the display and token retained for an in-process retry.
    func restoreBeforeDisplayDestruction() -> Bool {
        let restoration = primaryDisplayDriver.restore()
        hooks?.primaryDisplay(restoration)
        if restoration == .restorationFailed {
            hooks?.diag("teardown retained display: primary-display restoration can be retried")
            return false
        }
        return true
    }

    /// Releases a detached display only inside the granted process-global graph operation. Callers
    /// must drain the detached producer first; this method never races capture with VD destruction.
    func destroyDetachedDisplay(completion: @escaping (Bool) -> Void) {
        guard virtualDisplay != nil else {
            // A create/reconfigure may already be the active graph request but become stale after
            // disconnect increments the session generation. Close prevents new requests; terminal
            // completion waits for that exact authority to no-op and drain rather than misreporting
            // it as a topology restoration failure.
            displayGraphParticipant.close()
            displayGraphParticipant.whenDrained {
                self.resourceDrainBarrier.whenDrained(
                    dispatch: { [lifeQ = self.lifeQ] work in lifeQ.async(execute: work) }
                ) { completion(true) }
            }
            return
        }
        displayGraphParticipant.request(
            .destroy,
            operation: { [weak self] graphDone in
                guard let self else { graphDone(); return }
                self.runUnderResourceBarrier { [weak self] transactionDone in
                    guard let self else { graphDone(); transactionDone(); return }
                    let retainedDisplay = self.virtualDisplay
                    self.virtualDisplay = nil
                    self.captureSource = nil
                    withExtendedLifetime(retainedDisplay) {}
                    graphDone()
                    transactionDone()
                }
            },
            completion: { completion(true) }
        )
    }

    func setPrimaryDisplay(_ enabled: Bool) {
        primaryDisplayEnabled = enabled
        guard let display = virtualDisplay else {
            hooks?.primaryDisplay(enabled ? .waitingForDisplay : primaryDisplayDriver.restore())
            return
        }
        let state = enabled
            ? primaryDisplayDriver.promote(display)
            : primaryDisplayDriver.restore()
        hooks?.primaryDisplay(state)
        hooks?.diag("setPrimaryDisplay \(enabled) (live id=\(display.displayID))")
    }

    func setBitrate(_ mbps: Int) { mediaRouter.setBitrate(mbps) }
    func requestKeyframe(reason: String?) { mediaRouter.requestKeyframe(reason: reason) }
    func handleProbeAck(_ token: UInt32) { mediaRouter.handleProbeAck(token) }
    func handleOptionalVideoUnavailable() {
        mediaRouter.downgradeToReliable(reason: "tablet reports UDP starvation")
    }
    func handleAnchorAccepted(epoch: UInt64, sourceFrameID: UInt32) {
        mediaRouter.handleAnchorAccepted(epoch: epoch, sourceFrameID: sourceFrameID)
    }
    func handleRecoveryAccepted(_ control: MediaRecoveryControl) {
        mediaRouter.handleRecoveryAccepted(control)
    }
    func handleRecoveryOutput(_ control: MediaRecoveryControl) {
        mediaRouter.handleRecoveryOutput(control)
    }
    func handleInput(_ data: Data, policy: InputPolicy, generation: Int) {
        remoteInput.handle(data, policy: policy, generation: generation)
    }
    func handleText(_ text: String, policy: InputPolicy, generation: Int) {
        remoteInput.handleText(text, policy: policy, generation: generation)
    }
    func releaseInput(reason: String, generation: Int) {
        remoteInput.releaseAll(generation: generation)
        hooks?.diag("remote input ownership released reason=\(reason)")
    }
    func consumeMediaTelemetry() -> HostMediaTelemetrySnapshot { mediaRouter.consumeTelemetry() }
    func adaptiveTick() { mediaRouter.adaptiveTick() }

}
