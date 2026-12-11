import SuperconnectCore

extension MacPrivateReceiverService {
    func approvalRequested(_ request: MacPrivateResponderEnrollmentApprovalRequest) {
        let context = request.ownerContext
        guard lifecycle == .running, exactRecord(context) != nil else { return }
        MacPrivateReceiverDiagnosticLog.event(.approvalRequested)
        applyDisplayed(.admissionAwaitingApproval(
            generation: context.sessionGeneration.rawValue
        ), context: context)
        publishPresentation(force: false)
    }

    func approvalCompleted(
        _ request: MacPrivateResponderEnrollmentApprovalRequest,
        result: Result<Bool, MacPrivateResponderPlatformError>
    ) {
        let context = request.ownerContext
        guard lifecycle == .running, exactRecord(context) != nil else { return }
        let rejected: Bool
        switch result {
        case .success(let approved):
            rejected = !approved
            MacPrivateReceiverDiagnosticLog.event(approved ? .approvalApproved : .approvalRejected)
        case .failure:
            rejected = true
            MacPrivateReceiverDiagnosticLog.event(.approvalFailed)
        }
        if rejected {
            applyDisplayed(.admissionRejected(
                generation: context.sessionGeneration.rawValue
            ), context: context)
            publishPresentation(force: false)
        }
    }

    var displayedContext: MacPrivateSessionControlWireContext? {
        activeContext ?? foregroundContext
    }

    func applyDisplayed(
        _ fact: MacPrivateReceiverPresentationFact,
        context: MacPrivateSessionControlWireContext
    ) {
        guard displayedContext == context else { return }
        _ = presentationRuntime.apply(fact)
    }

    func apply(listenerFact: MacPrivateReceiverListenerPresentationFact) {
        let fact: MacPrivateReceiverPresentationFact
        switch listenerFact {
        case .starting: fact = .listenerStarting
        case .listening: fact = .listenerListening
        case .rebinding(let ready): fact = .listenerRebinding(anotherRouteReady: ready)
        case .retryScheduled(let delay, let ready):
            fact = .listenerRetryScheduled(delayMs: delay, anotherRouteReady: ready)
        case .failed: fact = .listenerFailed
        }
        _ = presentationRuntime.apply(fact)
    }

    func mediaProgressChanged(_ context: MacPrivateSessionControlWireContext) {
        guard let record = exactRecord(context),
              var progress = try? record.media.progressSnapshot(observedAtUS: observedNow())
        else { return }
        if progress.phase == .fatal {
            handleRecoverableFailure(context)
            guard let current = exactRecord(context), !current.releaseRequested,
                  let reset = try? current.media.progressSnapshot(observedAtUS: observedNow())
            else {
                if displayedContext == context { publishPresentation(force: false) }
                return
            }
            progress = reset
        }
        guard displayedContext == context else { return }
        let fact = MacPrivateReceiverProgressFact(
            generation: context.sessionGeneration.rawValue,
            phase: progress.phase,
            bottleneck: progress.bottleneck.stage,
            fatalReason: progress.fatalReason
        )
        if fact != lastProgressFact
            || presentationRuntime.snapshot.mediaProgressPhase != fact.phase
            || presentationRuntime.snapshot.mediaBottleneck != fact.bottleneck
            || presentationRuntime.snapshot.mediaFatalReason != fact.fatalReason {
            progressRevision = progressRevision == UInt64.max ? 1 : progressRevision + 1
            _ = presentationRuntime.apply(.mediaProgress(
                generation: fact.generation,
                revision: progressRevision,
                phase: fact.phase,
                bottleneck: fact.bottleneck,
                fatalReason: fact.fatalReason
            ))
            lastProgressFact = fact
        }
        publishPresentation(force: false)
    }

    func replayDisplayedOwner(_ context: MacPrivateSessionControlWireContext) {
        guard let record = exactRecord(context) else { return }
        negotiatedInputPolicy = record.inputPolicy
        progressRevision = 0
        lastProgressFact = nil
        _ = presentationRuntime.apply(.admissionAccepted(
            generation: context.sessionGeneration.rawValue
        ))
        if record.transportPhase == .active {
            _ = presentationRuntime.apply(.admissionAuthenticated(
                generation: context.sessionGeneration.rawValue
            ))
        }
        if record.capabilityCommitted {
            _ = presentationRuntime.apply(.capabilityCommitted(
                generation: context.sessionGeneration.rawValue,
                projection: projection
            ))
        }
        if record.sessionReady {
            _ = presentationRuntime.apply(.sessionReady(
                generation: context.sessionGeneration.rawValue
            ))
        }
        if let configuration = record.media.snapshot().configuration {
            _ = presentationRuntime.apply(.mediaConfigured(
                generation: context.sessionGeneration.rawValue,
                width: UInt32(configuration.width),
                height: UInt32(configuration.height)
            ))
            mediaProgressChanged(context)
        }
    }

    func receive(connectionEvent event: MacPrivateReceiverConnectionEvent) {
        emit(.connection(event))
        var credentialRecoveryChanged = false
        switch event {
        case .listener(let fact):
            apply(listenerFact: fact)
        case .ownerOpened(let context):
            credentialRecoveryChanged = invalidateCredentialRecovery()
            openOwner(context)
        case .cachedCredentialAuthenticationFailed(let failure):
            stageCredentialRecovery(failure)
        case .ownerPhaseChanged(let context, let phase):
            guard var record = exactRecord(context) else { return }
            record.transportPhase = phase
            records[context.owner] = record
            if phase == .active {
                activeContext = context
                foregroundContext = context
                if presentationRuntime.snapshot.generation == context.sessionGeneration.rawValue {
                    applyDisplayed(.admissionAuthenticated(
                        generation: context.sessionGeneration.rawValue
                    ), context: context)
                } else {
                    replayDisplayedOwner(context)
                }
            }
        case .capabilityCommitted(let context):
            guard var record = exactRecord(context) else { return }
            record.capabilityCommitted = true
            records[context.owner] = record
            applyDisplayed(.capabilityCommitted(
                generation: context.sessionGeneration.rawValue,
                projection: projection
            ), context: context)
        case .inputPolicyResolved(let context, let policy):
            guard var record = exactRecord(context) else { return }
            record.inputPolicy = policy
            records[context.owner] = record
            if policy != .remoteControl, inputOwnerContext == context {
                endInteractiveInput(reason: "input_policy_changed")
            }
            if displayedContext == context {
                negotiatedInputPolicy = policy
                // Policy is a displayed-owner fact even when the value-only presentation snapshot
                // itself is unchanged; force the callback so the UI cannot retain a stale gate.
                publishPresentation(force: true)
            }
        case .sessionReady(let context):
            guard var record = exactRecord(context) else { return }
            record.sessionReady = true
            records[context.owner] = record
            if record.transportPhase == .active { foregroundContext = context }
            applyDisplayed(.sessionReady(
                generation: context.sessionGeneration.rawValue
            ), context: context)
        case .sessionStreaming:
            break // Session Streaming is not proof that an AU reached the decoder.
        case .ownerFailed(let context, _):
            guard var record = exactRecord(context) else { return }
            record.releaseRequested = true
            records[context.owner] = record
            applyDisplayed(.sessionFailed(
                generation: context.sessionGeneration.rawValue
            ), context: context)
        case .ownerReleased(let context, _):
            retireOwner(context)
            credentialRecoveryChanged = promoteCredentialRecovery(afterReleased: context)
        case .ownerRejected:
            if activeContext == nil { emptyDetail = "连接被拒绝。" }
        case .transportFatal:
            releaseAllOwners(resetEmptyState: false)
            _ = presentationRuntime.apply(.listenerFailed)
            emptyDetail = "接收传输已停止。"
        }
        publishPresentation(force: credentialRecoveryChanged)
    }

    func publishPresentation(force: Bool) {
        let next = makePresentation()
        guard force || next != presentation else { return }
        if next.snapshot.phase != presentation.snapshot.phase {
            MacPrivateReceiverDiagnosticLog.phase(next.snapshot.phase)
        }
        presentation = next
        emit(.presentationChanged(next))
        callbacks.onPresentation(next)
    }

    func makePresentation() -> MacPrivateReceiverDashboardPresentation {
        guard let context = displayedContext,
              let record = exactRecord(context) else {
            return MacPrivateReceiverServiceEvidenceProjection.make(
                snapshot: presentationRuntime.snapshot,
                detail: emptyDetail,
                context: nil,
                media: nil,
                progress: nil
            )
        }
        let media = record.media.snapshot()
        let progress = try? record.media.progressSnapshot(observedAtUS: observedNow())
        return MacPrivateReceiverServiceEvidenceProjection.make(
            snapshot: presentationRuntime.snapshot,
            context: context,
            media: media,
            progress: progress ?? nil
        )
    }

    func observedNow() -> UInt64 { max(1, nowUS()) }
}
