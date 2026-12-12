import Foundation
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
    #if SC_MAC_PRIVATE_RECEIVER
    let receiverViewModel: MacPrivateReceiverViewModel
    private(set) var receiverService: MacPrivateReceiverService?
    private let receiverPairingRuntime: MacPairingRuntimeContext
    let receiverMirrorPresenter: MacPrivateReceiverMirrorWindowPresenter
    #endif

    init(
        opticalEvidenceSessionLease: MacOpticalEvidenceSessionLease? = nil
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
        #if SC_MAC_PRIVATE_RECEIVER
        let receiverViewModel = MacPrivateReceiverViewModel()
        self.receiverViewModel = receiverViewModel
        self.receiverMirrorPresenter = MacPrivateReceiverMirrorWindowPresenter(model: receiverViewModel)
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
            engineFor: { _ in
                HostConnection(
                    pairingRuntime: pairingRuntime,
                    opticalEvidenceSessionLease: opticalEvidenceSessionLease,
                    primaryDisplayDriver: OptionalPrimaryDisplayDriver(owner: primaryDisplayOwner),
                    displayGraph: displayGraph
                )
            },
            policy: DefaultConnectionPolicy(),     // single-active-per-physical-tablet (see docs/CONFLICTS.md)
            // Wireless reconnects dial the FRESHEST known endpoint (weak store — the store outlives
            // the coordinator here, but the closure must not keep it alive for tests/mocks). The
            // AppEnvironment and DeviceStore share MainActor isolation; the async callback preserves
            // that boundary without manufacturing an unnecessary suspension point.
            endpointRefresher: { [weak store] device in await store?.refreshEndpoint(for: device) }
        )
        viewModel = AppViewModel(store: store, coordinator: coordinator, manual: manual)
    }

    #if SC_MAC_PRIVATE_RECEIVER
    func startPrivateReceiver() {
        if receiverService == nil || receiverViewModel.lifecycle == .stopped {
            guard rebuildPrivateReceiver() else { return }
        }
        receiverViewModel.start()
    }

    func takePrivateReceiverShutdownWork() -> AppShutdownWork? {
        receiverViewModel.takeApplicationShutdownWork().map { receiverWork in
            AppShutdownWork(label: "receiver") {
                receiverWork.perform()
            }
        }
    }

    private func rebuildPrivateReceiver() -> Bool {
        receiverService = nil
        do {
            let service = try MacPrivateReceiverComposition.makeService(
                pairingRuntime: receiverPairingRuntime,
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
