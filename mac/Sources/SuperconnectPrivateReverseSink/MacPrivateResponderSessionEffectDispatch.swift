import SuperconnectCore

extension MacPrivateResponderSessionDriver {
    func execute(_ effects: [PortableSecureConnectionEffect]) throws {
        for effect in effects {
            switch effect {
            case .session(let sessionEffect):
                try execute([sessionEffect])
            case .prepareRecordContext(let generation, let operation):
                try executePrepareRecordContext(
                    generation: generation,
                    operation: operation
                )
            case .activateRecords(let generation, let operation):
                try executeActivateRecords(
                    generation: generation,
                    operation: operation
                )
            case .disposeRecords(let generation):
                guard generation == configuration.generation else {
                    throw MacPrivateResponderSessionDriverError.malformedCoreEffect
                }
                clearSensitiveArtifacts()
            }
        }
    }

    func execute(_ effects: [PortableSessionEffect]) throws {
        for effect in effects {
            switch effect.kind {
            case .openTransport:
                try executeOpenTransport(effect)
            case .armHandshakeTimer:
                try executeArmTimer(effect)
            case .cancelHandshakeTimer:
                try executeCancelTimer(effect)
            case .loadCredential:
                try executeLoadCredential(effect)
            case .requestEnrollmentApproval:
                try executeEnrollmentApproval(effect)
            case .prepareEnrollment:
                try executePrepareEnrollment(effect)
            case .generateChallenge:
                try executeGenerateChallenge(effect)
            case .sendHelloAck:
                try executeSendHelloAck(effect)
            case .sendEnrollment:
                try executeSendEnrollment(effect)
            case .verifyPeerProof:
                try executeVerifyPeerProof(effect)
            case .claimAdmission:
                try executeClaimAdmission(effect)
            case .createMutualProof:
                try executeCreateMutualProof(effect)
            case .submitFinalAuthAck:
                try executeFinalAuthAck(effect)
            case .submitFinalHelloAck:
                try executeFinalHelloAck(effect)
            case .writeCredential:
                try executeWriteCredential(effect)
            case .cancelCredentialWrite:
                try executeCancelCredentialWrite(effect)
            case .commitCapabilities:
                try executeCommitCapabilities(effect)
            case .notifyReady:
                observer.sessionReady(generation: configuration.generation)
            case .notifyStreaming:
                observer.sessionStreaming(generation: configuration.generation)
            case .closeTransport:
                pending.removeAll()
                pendingSends.removeAll()
                transport.close(generation: configuration.generation)
            case .notifyClosed:
                notifyCachedCredentialFailureIfNeeded()
                observer.sessionClosed(generation: configuration.generation)
            case .releaseAdmission:
                guard let claim = effect.admissionClaim else {
                    throw MacPrivateResponderSessionDriverError.malformedCoreEffect
                }
                admission.release(generation: configuration.generation, claim: claim)
            case .notifyFatal:
                guard let reason = effect.fatalReason else {
                    throw MacPrivateResponderSessionDriverError.malformedCoreEffect
                }
                if reason == .authenticationRequired
                    || reason == .authenticationFailed
                    || reason == .unexpectedReenrollment {
                    notifyCachedCredentialFailureIfNeeded()
                }
                observer.sessionFatal(generation: configuration.generation, reason: reason)
            case .sendHello, .openEnrollment, .createAuthProof, .sendAuth,
                 .verifyMutualProof:
                throw MacPrivateResponderSessionDriverError.malformedCoreEffect
            }
        }
    }

    private func notifyCachedCredentialFailureIfNeeded() {
        guard !cachedCredentialAuthenticated,
              !cachedCredentialFailureNotified,
              let peer = cachedCredentialPeer else { return }
        cachedCredentialFailureNotified = true
        observer.cachedCredentialAuthenticationFailed(
            generation: configuration.generation,
            peer: peer
        )
    }

    private func executePrepareRecordContext(
        generation: PortableSessionGeneration,
        operation: PortableSessionOperationID
    ) throws {
        guard generation == configuration.generation else {
            throw MacPrivateResponderSessionDriverError.malformedCoreEffect
        }
        defer { clearPendingRecordMaterial() }
        guard let material = pendingRecordMaterial else {
            try execute(try runtime.recordMaterialPrepared(
                operation: operation,
                secret: nil,
                responderChallenge: nil,
                initiatorChallenge: nil
            ))
            return
        }
        let effects = try material.withData { secret, responderChallenge, initiatorChallenge in
            try runtime.recordMaterialPrepared(
                operation: operation,
                secret: secret,
                responderChallenge: responderChallenge,
                initiatorChallenge: initiatorChallenge
            )
        }
        try execute(effects)
    }

    private func executeActivateRecords(
        generation: PortableSessionGeneration,
        operation: PortableSessionOperationID
    ) throws {
        guard generation == configuration.generation else {
            throw MacPrivateResponderSessionDriverError.malformedCoreEffect
        }
        // Core already owns the constructed Record layer; there is no asynchronous platform
        // resource to install on macOS before acknowledging this effect.
        let effects = try runtime.recordsActivated(operation: operation, success: true)
        cachedCredentialAuthenticated = true
        try execute(effects)
    }

    private func executeArmTimer(_ effect: PortableSessionEffect) throws {
        guard let token = effect.timerToken, activeTimer == nil else {
            throw MacPrivateResponderSessionDriverError.malformedCoreEffect
        }
        let context = MacPrivateResponderTimerContext(
            generation: configuration.generation,
            token: token
        )
        activeTimer = context
        MacPrivateReceiverDiagnosticLog.event(.handshakeTimerArmed)
        timer.arm(context: context) { [weak self] fired in
            self?.withLock {
                guard self?.activeTimer == fired,
                      fired.generation == self?.configuration.generation else { return }
                self?.activeTimer = nil
                MacPrivateReceiverDiagnosticLog.event(.handshakeTimerFired)
                self?.drive(.timerFired(token: fired.token))
            }
        }
    }

    private func executeCancelTimer(_ effect: PortableSessionEffect) throws {
        guard let token = effect.timerToken else {
            throw MacPrivateResponderSessionDriverError.malformedCoreEffect
        }
        let context = MacPrivateResponderTimerContext(
            generation: configuration.generation,
            token: token
        )
        guard activeTimer == context || activeTimer == nil else { return }
        activeTimer = nil
        MacPrivateReceiverDiagnosticLog.event(.handshakeTimerCancelled)
        timer.cancel(context: context)
    }
}
