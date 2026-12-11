import Foundation

private enum IPadStoreOperation {
    case purchase(String)
    case restore
}

@MainActor
final class IPadCommercialAccessGate {
    let configuration: IPadCommercialLicenseConfiguration?
    private(set) var grant: IPadCommercialRuntimeGrant?
    private(set) var purchaseCoordinator: IPadStorePurchaseCoordinator?
    private var accessRuntime: IPadCommercialAccessRuntime?
    private var licenseExchange: IPadCommercialLicenseExchange?
    private var grantRefreshTask: Task<Void, Never>?
    private var grantRefreshID: UUID?
    private var storeOperationTask: Task<Void, Never>?
    private var storeOperationID: UUID?
    private var accountDeletionOwner: IPadAccountDeletionOwner?
    private(set) var emailActivation: IPadEmailActivationOwner?
    private(set) var accountSession: IPadEmailAccountSession?
    private(set) var accountDeletionLocalStatus: IPadAccountDeletionLocalStatus
    var onGrantChanged: ((Bool) -> Void)?
    var onActivationStateChanged: ((IPadCommercialActivationState) -> Void)?
    var onStoreStateChanged: ((IPadStorePurchaseState) -> Void)?
    var onAccountSessionChanged: ((Bool) -> Void)?
    var onAccountDeletionStateChanged: ((IPadAccountDeletionState) -> Void)?

    init(bundle: Bundle = .main) {
        configuration = try? IPadCommercialLicenseConfiguration.load(bundle: bundle)
        grant = nil
        purchaseCoordinator = nil
        accessRuntime = configuration.map { IPadCommercialAccessRuntime(configuration: $0) }
        licenseExchange = nil
        grantRefreshTask = nil
        grantRefreshID = nil
        storeOperationTask = nil
        storeOperationID = nil
        accountDeletionOwner = nil
        accountSession = nil
        switch accessRuntime?.accountDeletionFenceState() {
        case .pendingCleanup:
            accountDeletionLocalStatus = .serverDeletedLocalCleanupPartial
        case .complete:
            accountDeletionLocalStatus = .serverDeleted
        case nil:
            accountDeletionLocalStatus = .none
        }
        if let codeURL = configuration?.emailCodeURL,
           let sessionURL = configuration?.emailSessionURL,
           let endpoints = try? IPadEmailActivationEndpoints(
               codeURL: codeURL, sessionURL: sessionURL
           ) {
            let activation = IPadEmailActivationOwner(
                transport: IPadEmailActivationHTTPTransport(endpoints: endpoints)
            )
            activation.onState = { [weak self] state in
                self?.onActivationStateChanged?(state)
            }
            activation.onAccountAuthenticated = { [weak self] account in
                self?.acceptAuthenticatedAccount(account)
            }
            emailActivation = activation
        } else {
            emailActivation = nil
        }
        if let sessionURL = configuration?.emailSessionURL,
           let endpoint = try? IPadAccountDeletionEndpoint(emailSessionURL: sessionURL) {
            let deletion = IPadAccountDeletionOwner(
                transportFactory: { account in
                    IPadAccountDeletionHTTPTransport(endpoint: endpoint, account: account)
                },
                isCurrentSession: { [weak self] account in
                    self?.accountSession === account
                },
                verifiedCompletion: { [weak self] account in
                    self?.completeAccountDeletion(account) ?? false
                }
            )
            deletion.onState = { [weak self] state in
                self?.handleAccountDeletionState(state)
            }
            accountDeletionOwner = deletion
        }
    }

#if IPAD_ACCOUNT_DELETION_FIXTURE
    init(
        fixtureAccountSession: IPadEmailAccountSession,
        fixturePurchaseCoordinator: IPadStorePurchaseCoordinator,
        fixtureDeletionTransport: any IPadAccountDeletionTransporting,
        fixtureGrant: IPadCommercialRuntimeGrant
    ) {
        configuration = nil
        grant = fixtureGrant
        purchaseCoordinator = fixturePurchaseCoordinator
        accessRuntime = nil
        licenseExchange = nil
        grantRefreshTask = nil
        grantRefreshID = nil
        storeOperationTask = nil
        storeOperationID = nil
        accountDeletionOwner = nil
        emailActivation = nil
        accountSession = fixtureAccountSession
        accountDeletionLocalStatus = .none
        let deletion = IPadAccountDeletionOwner(
            transportFactory: { _ in fixtureDeletionTransport },
            isCurrentSession: { [weak self] account in
                self?.accountSession === account
            },
            verifiedCompletion: { [weak self] account in
                self?.completeAccountDeletion(account) ?? false
            }
        )
        deletion.onState = { [weak self] state in
            self?.handleAccountDeletionState(state)
        }
        accountDeletionOwner = deletion
        fixturePurchaseCoordinator.onServerVerificationInFlightChanged = {
            [weak self, weak fixturePurchaseCoordinator] _ in
            guard let self, self.purchaseCoordinator === fixturePurchaseCoordinator else { return }
            self.publishAccountDeletionAvailability()
        }
    }
#endif

    var castingAuthorized: Bool { grant != nil }

    var activationState: IPadCommercialActivationState {
        emailActivation?.state ?? .locked
    }

    var hasAuthenticatedAccount: Bool { accountSession != nil }

    var accountDeletionState: IPadAccountDeletionState {
        accountDeletionOwner?.state ?? .idle
    }

    var isAccountDeletionAvailable: Bool {
        guard accountSession != nil, let accountDeletionOwner else { return false }
        return storeOperationTask == nil
            && purchaseCoordinator?.serverVerificationInFlight != true
            && accountDeletionOwner.state != .deleting
    }

    func requestEmailCode(_ email: String) {
        emailActivation?.requestCode(email: email)
    }

    func verifyEmailCode(_ code: String) {
        emailActivation?.verifyCode(code)
    }

    func cancelEmailActivation() {
        accountDeletionOwner?.invalidate()
        cancelGrantRefresh()
        detachStoreCoordinator()
        emailActivation?.cancel()
        accountSession?.clear()
        accountSession = nil
        onAccountSessionChanged?(false)
        onStoreStateChanged?(.unavailable)
    }

    func purchaseSupporter() {
        guard let coordinator = purchaseCoordinator, storeOperationTask == nil else { return }
        guard emailActivation?.beginPaymentOrRestore() ?? (accountSession != nil) else { return }
        startStoreOperation(.purchase(coordinator.supporterProductID), coordinator: coordinator)
    }

    func purchaseAllDevice() {
        guard let coordinator = purchaseCoordinator, storeOperationTask == nil else { return }
        guard emailActivation?.beginPaymentOrRestore() ?? (accountSession != nil) else { return }
        startStoreOperation(.purchase(coordinator.allDeviceProductID), coordinator: coordinator)
    }

    func restorePurchases() {
        guard let coordinator = purchaseCoordinator, storeOperationTask == nil else { return }
        guard emailActivation?.beginPaymentOrRestore() ?? (accountSession != nil) else { return }
        startStoreOperation(.restore, coordinator: coordinator)
    }

    func deleteAccount() {
        guard isAccountDeletionAvailable,
              let accountSession, let accountDeletionOwner else { return }
        // No await occurs between admission and pausing passive Transaction.updates verification.
        purchaseCoordinator?.stopObservingTransactions()
        accountDeletionOwner.deleteAccount(session: accountSession)
    }

    /// Only a device-bound SC-LICENSE token restored from the protected cache can unlock casting.
    /// An unconfigured or unverifiable build remains locked regardless of local StoreKit state.
    func restoreCachedGrant() -> Bool {
        guard let accessRuntime else { grant = nil; return false }
        do {
            setGrant(try accessRuntime.restoreCachedGrant().grant)
            accountDeletionLocalStatus = .none
            return true
        } catch {
            accessRuntime.revokeLocalGrant()
            setGrant(nil)
            return false
        }
    }

    /// Revocation and authoritative refresh failures remove both in-memory and Keychain state.
    func invalidateGrant() {
        accountDeletionOwner?.invalidate()
        cancelGrantRefresh()
        accessRuntime?.revokeLocalGrant()
        emailActivation?.invalidateGrant()
        accountSession?.clear()
        accountSession = nil
        onAccountSessionChanged?(false)
        setGrant(nil)
    }

    /// Attaches StoreKit only after an external account session exists. Store verification never
    /// changes `grant`; a separately verified SC-LICENSE response is still required to unlock.
    func configureStore(
        account: any IPadCommercialAccountSession,
        storeKit: any IPadStoreKitEffecting = IPadStoreKit2Effect()
    ) throws {
        guard let configuration,
              configuration.environment != .unconfigured,
              let url = configuration.storeVerificationURL,
              let refreshURL = configuration.grantExchangeURL,
              let accessRuntime else {
            throw IPadCommercialConfigurationError.malformed
        }
        let transport = IPadStoreReferenceHTTPTransport(
            endpoint: try IPadStoreReferenceEndpoint(url: url),
            account: account
        )
        let coordinator = try IPadStorePurchaseCoordinator(
            supporterProductID: configuration.supporterProductID,
            allDeviceProductID: configuration.allDeviceProductID,
            appAccountToken: account.appAccountToken,
            storeKit: storeKit,
            server: transport
        )
        let licenseTransport = IPadCommercialLicenseHTTPTransport(
            endpoints: try IPadCommercialLicenseServiceEndpoints(refreshURL: refreshURL),
            account: account
        )
        cancelGrantRefresh()
        detachStoreCoordinator()
        licenseExchange = IPadCommercialLicenseExchange(
            runtime: accessRuntime,
            transport: licenseTransport,
            audience: configuration.audience
        )
        // `.awaitingSignedGrant` only triggers this signed-grant refresh; Store state never
        // directly authorizes casting.
        coordinator.onSignedGrantRefreshRequired = { [weak self, weak coordinator] in
            guard let self, self.purchaseCoordinator === coordinator else { return }
            self.scheduleSignedGrantRefresh()
        }
        coordinator.onEntitlementInvalidated = { [weak self, weak coordinator] in
            guard let self, self.purchaseCoordinator === coordinator else { return }
            self.invalidateGrant()
        }
        coordinator.onServerVerificationInFlightChanged = { [weak self, weak coordinator] _ in
            guard let self, self.purchaseCoordinator === coordinator else { return }
            self.publishAccountDeletionAvailability()
        }
        coordinator.onState = { [weak self, weak coordinator] state in
            guard let self, self.purchaseCoordinator === coordinator else { return }
            if state == .cancelled || state == .failed {
                self.emailActivation?.returnToAccountAuthenticatedAfterStoreFailure()
            }
            self.onStoreStateChanged?(state)
        }
        accountSession = account as? IPadEmailAccountSession
        purchaseCoordinator = coordinator
        coordinator.startObservingTransactions()
        Task { @MainActor in await coordinator.loadProducts() }
    }

    private func scheduleSignedGrantRefresh() {
        let refreshID = UUID()
        grantRefreshID = refreshID
        grantRefreshTask?.cancel()
        guard let licenseExchange, let accessRuntime else {
            grantRefreshTask = nil
            setGrant(nil)
            return
        }
        if let activation = emailActivation {
            guard activation.beginEnrollingDevice(), activation.beginRefreshingGrant() else {
                accessRuntime.revokeLocalGrant()
                activation.invalidateGrant()
                setGrant(nil)
                return
            }
        }
        grantRefreshTask = Task { @MainActor [weak self] in
            do {
                _ = try await licenseExchange.enroll()
                try Task.checkCancellation()
                let verified = try await licenseExchange.refresh()
                try Task.checkCancellation()
                guard self?.grantRefreshID == refreshID else { return }
                if let activation = self?.emailActivation,
                   !activation.acceptVerifiedGrant(verified) {
                    accessRuntime.revokeLocalGrant()
                    activation.invalidateGrant()
                    self?.setGrant(nil)
                    return
                }
                self?.accountDeletionLocalStatus = .none
                self?.setGrant(verified.grant)
            } catch is CancellationError {
                return
            } catch {
                guard self?.grantRefreshID == refreshID else { return }
                accessRuntime.revokeLocalGrant()
                self?.emailActivation?.invalidateGrant()
                self?.setGrant(nil)
            }
            guard self?.grantRefreshID == refreshID else { return }
            self?.grantRefreshTask = nil
        }
    }

    private func acceptAuthenticatedAccount(_ account: IPadEmailAccountSession) {
        accountDeletionOwner?.invalidate()
        if accountSession !== account { accountSession?.clear() }
        accountSession = account
        onAccountSessionChanged?(true)
        try? configureStore(account: account)
    }

    private func startStoreOperation(
        _ operation: IPadStoreOperation,
        coordinator: IPadStorePurchaseCoordinator
    ) {
        let identifier = UUID()
        storeOperationID = identifier
        storeOperationTask = Task { @MainActor [weak self, weak coordinator] in
            guard let coordinator else { return }
            switch operation {
            case .purchase(let productID):
                await coordinator.purchase(productID: productID)
            case .restore:
                await coordinator.restore()
            }
            guard let self, self.storeOperationID == identifier,
                  self.purchaseCoordinator === coordinator else { return }
            self.storeOperationTask = nil
            self.storeOperationID = nil
            self.publishAccountDeletionAvailability()
        }
        publishAccountDeletionAvailability()
    }

    private func cancelGrantRefresh() {
        grantRefreshTask?.cancel()
        grantRefreshTask = nil
        grantRefreshID = nil
    }

    private func detachStoreCoordinator() {
        storeOperationTask?.cancel()
        storeOperationTask = nil
        storeOperationID = nil
        if let coordinator = purchaseCoordinator {
            coordinator.onSignedGrantRefreshRequired = nil
            coordinator.onEntitlementInvalidated = nil
            coordinator.onServerVerificationInFlightChanged = nil
            coordinator.onState = nil
            coordinator.stopObservingTransactions()
        }
        purchaseCoordinator = nil
        licenseExchange = nil
    }

    /// Runs in one MainActor turn only after the exact current operation receives empty 204.
    private func completeAccountDeletion(_ account: IPadEmailAccountSession) -> Bool {
        guard accountSession === account else { return false }
        let pendingFencePersisted = accessRuntime?.persistAccountDeletionFence(
            .pendingCleanup
        ) ?? false
        cancelGrantRefresh()
        detachStoreCoordinator()
        let grantRemoved = accessRuntime?.revokeLocalGrant() ?? false
        account.clear()
        emailActivation?.invalidateGrant()
        accountSession = nil
        let complete = pendingFencePersisted && grantRemoved
            && (accessRuntime?.persistAccountDeletionFence(.complete) ?? false)
        accountDeletionLocalStatus = complete
            ? .serverDeleted : .serverDeletedLocalCleanupPartial
        onStoreStateChanged?(.unavailable)
        onAccountSessionChanged?(false)
        setGrant(nil)
        return complete
    }

    private func setGrant(_ value: IPadCommercialRuntimeGrant?) {
        grant = value
        onGrantChanged?(value != nil)
    }

    private func publishAccountDeletionAvailability() {
        onAccountDeletionStateChanged?(accountDeletionState)
    }

    private func handleAccountDeletionState(_ state: IPadAccountDeletionState) {
        if state == .failed {
            purchaseCoordinator?.startObservingTransactions()
        }
        onAccountDeletionStateChanged?(state)
    }
}

// Legacy platform-gate token retained after the locked view moved to its own App module.
// setButtonsEnabled(coordinator != nil)
