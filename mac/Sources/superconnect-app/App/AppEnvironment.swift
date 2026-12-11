import Foundation
import SuperconnectBaselineEntitlement
import SuperconnectMacCommercial
import SuperconnectMacPlatform
import SuperconnectPrivateMirrorPrimary
#if SC_MAC_PRIVATE_RECEIVER
import SuperconnectPrivateReverseSink
#endif

/// Composition root — the ONE place concrete services are constructed and wired. Adding
/// wireless discovery or symmetric roles is a one-line edit here; nothing else changes.
/// @MainActor: it owns the @MainActor DeviceStore and is only ever touched from the app delegate /
/// SwiftUI (main thread).
@MainActor
final class AppEnvironment {
    let store: DeviceStore
    let coordinator: ConnectionCoordinator
    let viewModel: AppViewModel
    let commercialAccessViewModel: CommercialAccessViewModel
    /// Formal composition starts locked and accepts only a locally verified SC-LICENSE-v1/v2 grant.
    let entitlements: StandardEntitlementProvider
    private let commercialAccessRuntime: MacCommercialAccessRuntime?
    private let commercialLicenseExchange: MacCommercialLicenseExchange?
    private let commercialRuntimeClient: MacCommercialRuntimeClient?
    #if SC_MAC_PRIVATE_RECEIVER
    let receiverViewModel: MacPrivateReceiverViewModel
    private(set) var receiverService: MacPrivateReceiverService?
    private let receiverPairingRuntime: MacPairingRuntimeContext
    let receiverMirrorPresenter: MacPrivateReceiverMirrorWindowPresenter
    #endif

    init(
        opticalEvidenceSessionLease: MacOpticalEvidenceSessionLease? = nil,
        commercialAccountAuthorizer: (any MacCommercialRequestAuthorizing)? = nil
    ) {
        #if SC_INTERNAL_ROOT_TEST_ACCESS
        let pairingProduct = MacPairingProduct.internalRoot
        guard let pairingDefaults = UserDefaults(suiteName: "com.superconnect.root.internal") else {
            fatalError("internal root pairing defaults unavailable")
        }
        #else
        let pairingProduct = MacPairingProduct.standard
        let pairingDefaults = UserDefaults.standard
        #endif
        let pairingRuntime: MacPairingRuntimeContext
        do {
            pairingRuntime = try MacPairingRuntimeFactory.make(
                product: pairingProduct,
                legacyDefaults: pairingDefaults
            )
        } catch {
            fatalError("secure pairing identity unavailable; refusing unstable session identity")
        }
        #if SC_MAC_PRIVATE_RECEIVER
        receiverPairingRuntime = pairingRuntime
        receiverService = nil
        #endif
        let manual = ManualDiscovery()
        let entitlementProvider: StandardEntitlementProvider
        let activationService: MacCommercialActivationService? = nil
        var runtimeClient: MacCommercialRuntimeClient?
        #if SC_INTERNAL_ROOT_TEST_ACCESS
        // Explicitly scoped maintainer test access. This is an in-memory capability projection,
        // never a CommercialRuntimeGrant, signed token, checkout or provider result.
        entitlementProvider = StandardEntitlementProvider(.allDevice)
        commercialAccessRuntime = nil
        commercialLicenseExchange = nil
        commercialRuntimeClient = nil
        #else
        entitlementProvider = StandardEntitlementProvider()
        let legacyRuntime = try? MacCommercialAccessRuntime(provider: entitlementProvider)
        switch MacCommercialRuntimeConfiguration.load() {
        case .absent, .malformed:
            // Direct production is SDK-only. Missing or malformed explicit operator input remains
            // locked and must never reactivate the retired email/grant HTTP composition. Retain the
            // local verifier object only so existing secure state is preserved, not consumed.
            commercialAccessRuntime = legacyRuntime
            commercialLicenseExchange = nil
            entitlementProvider.lock()
        case let .configured(configuration):
            commercialAccessRuntime = legacyRuntime
            commercialLicenseExchange = nil
            if let runtime = legacyRuntime,
               let client = try? MacCommercialRuntimeClient(
                   configuration: configuration,
                   grantRuntime: runtime
               ) {
                runtimeClient = client
            } else {
                entitlementProvider.lock()
            }
        }
        commercialRuntimeClient = runtimeClient
        #endif
        entitlements = entitlementProvider
        commercialAccessViewModel = CommercialAccessViewModel(
            service: activationService,
            runtimeAccess: runtimeClient
        )
        #if SC_MAC_PRIVATE_RECEIVER
        let receiverViewModel = MacPrivateReceiverViewModel()
        self.receiverViewModel = receiverViewModel
        self.receiverMirrorPresenter = MacPrivateReceiverMirrorWindowPresenter(model: receiverViewModel)
        // Construct no receiver capability while locked. The first verified legacy/internal
        // all-device grant creates the service through startPrivateReceiver(); signed-v2 incoming
        // directions remain closed until the listener has a trustworthy source-platform binding.
        #endif
        let primaryDisplayOwner = PrimaryDisplayTopologyOwner()
        let displayGraph = DisplayGraphMutationCoordinator(
            hasRetainedPrimaryTopology: { primaryDisplayOwner.hasRetainedTopology }
        )
        store = DeviceStore(sources: [
            WiredDiscovery(),          // wired: HarmonyOS tablets over hdc
            AndroidWiredDiscovery(),   // wired: Android tablets over adb (generic; brand niceties layer on later)
            manual,                  // wireless: user-entered IPs (mDNS-blocked fallback)
            WirelessDiscovery(),     // wireless: mDNS/Bonjour auto-discovery (same subnet)
            BleDiscovery(),          // wireless: BLE bootstrap (cross-subnet auto-discovery + token)
        ])
        coordinator = ConnectionCoordinator(
            // Tunnel chosen by ENDPOINT so wired bridges coexist (hdc / adb / future). Wireless dials direct.
            tunnelFor: { endpoint in
                switch endpoint {
                case .wiredHdc: return HdcFportTunnel()
                case .wiredAdb: return AdbFportTunnel()
                case .tcp:      return DirectTunnel()
                }
            },
            engineFor: { context in
                HostConnection(
                    pairingRuntime: pairingRuntime,
                    opticalEvidenceSessionLease: opticalEvidenceSessionLease,
                    primaryDisplayDriver: OptionalPrimaryDisplayDriver(owner: primaryDisplayOwner),
                    displayGraph: displayGraph,
                    commercialDirectionAdmission: MacCommercialDirectionAdmission(
                        entitlements: entitlementProvider.current,
                        expectedPeerPlatform: context.endpoint.trustedCommercialPeerPlatform
                    )
                )
            },
            policy: DefaultConnectionPolicy(),     // single-active-per-physical-tablet (see docs/CONFLICTS.md)
            // Wireless reconnects dial the FRESHEST known endpoint (weak store — the store outlives
            // the coordinator here, but the closure must not keep it alive for tests/mocks). The
            // AppEnvironment and DeviceStore share MainActor isolation; the async callback preserves
            // that boundary without manufacturing an unnecessary suspension point.
            endpointRefresher: { [weak store] device in await store?.refreshEndpoint(for: device) }
        )
        viewModel = AppViewModel(store: store, coordinator: coordinator, manual: manual, entitlements: entitlements)
        if let runtimeClient {
            runtimeClient.onAccessUpdate = { [weak commercialAccessViewModel] grant in
                if let grant {
                    commercialAccessViewModel?.acceptRuntimeGrant(grant)
                } else {
                    commercialAccessViewModel?.lockFromRuntime()
                }
            }
            // SDK 1.3 re-verifies cached SC-LICENSE-v2 through its additive C ABI before any
            // direction is projected. The retained 1.1 path continues to use the v1 verifier.
            runtimeClient.restoreCachedAccess()
        }
        // Discovery begins from AppViewModel.onAppear only after a verified commercial grant.
    }

    func commercialRuntimeDidBecomeActive() {
        commercialRuntimeClient?.applicationDidBecomeActive()
    }

    func shutdownCommercialRuntime() {
        commercialRuntimeClient?.shutdown()
    }

    func enrollCommercialDevice() async throws -> MacCommercialEnrollmentReceipt {
        guard let commercialLicenseExchange else {
            throw MacCommercialAccessError.unconfigured
        }
        return try await commercialLicenseExchange.enroll()
    }

    func refreshCommercialGrant() async throws -> VerifiedCommercialGrant {
        guard let commercialLicenseExchange else {
            throw MacCommercialAccessError.unconfigured
        }
        return try await commercialLicenseExchange.refresh()
    }

    #if SC_MAC_PRIVATE_RECEIVER
    func startPrivateReceiver() {
        guard let authorization = MacPrivateReceiverProductAuthorization.verifiedRuntimeGrant(
            entitlements.current
        ) else { return }
        if receiverService == nil || receiverViewModel.lifecycle == .stopped {
            guard rebuildPrivateReceiver(authorization: authorization) else { return }
        }
        receiverViewModel.start()
    }

    func stopPrivateReceiver() {
        // Keep the pre-constructed service idle while locked. Once a listener has run, the
        // receiver service owns a terminal lifetime and is replaced on the next authorized start.
        guard receiverViewModel.lifecycle != .idle else { return }
        receiverViewModel.stop()
    }

    func takePrivateReceiverShutdownWork() -> AppShutdownWork? {
        receiverViewModel.takeApplicationShutdownWork().map { receiverWork in
            AppShutdownWork(label: "receiver") {
                receiverWork.perform()
            }
        }
    }

    private func rebuildPrivateReceiver(
        authorization: MacPrivateReceiverProductAuthorization
    ) -> Bool {
        receiverService = nil
        do {
            let service = try MacPrivateReceiverComposition.makeService(
                pairingRuntime: receiverPairingRuntime,
                authorization: authorization,
                model: receiverViewModel
            )
            guard receiverViewModel.attach(service) else {
                _ = service.stop()
                receiverViewModel.markUnavailable("接收服务未能绑定唯一画面区域；请重新启动应用。")
                return false
            }
            receiverService = service
            return true
        } catch {
            receiverViewModel.markUnavailable("接收服务初始化失败；请重新启动应用。")
            return false
        }
    }
    #endif
}
