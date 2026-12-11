import AppKit
import SwiftUI
import Combine
import Darwin
import SuperconnectAppStandardComposition
import SuperconnectBaselineEntitlement
import SuperconnectCoreFFI
import SuperconnectPrivateMirrorPrimary
import SuperconnectPrivateUdp
#if SC_MAC_PRIVATE_RECEIVER
import SuperconnectPrivateReverseSink
#endif

/// Windowed app: a main window hosts the device dashboard (sidebar + detail), and a menu-bar
/// status item gives quick access + reflects connection state. Dock icon present (.regular).
@main
struct SuperconnectApp {
    static func main() {
        if let observerExitStatus = MacCoreABIObserverCommand.runIfRequested() {
            Darwin.exit(observerExitStatus)
        }
        if let permissionExitStatus = MacPermissionObserverCommand.runIfRequested() {
            Darwin.exit(permissionExitStatus)
        }
        let opticalEvidenceLease: MacOpticalEvidenceSessionLease?
        do {
            let launch = try MacOpticalEvidenceLaunchEntry.resolve { path in
                let identity = try MacOpticalEvidenceProcessIdentity.current()
                return try MacOpticalEvidenceLaunchLoader(
                    identity: identity,
                    nowUnixSeconds: {
                        UInt64(max(0, Date().timeIntervalSince1970.rounded(.down)))
                    }
                ).load(path: path)
            }
            opticalEvidenceLease = launch.evidenceGrant.map {
                MacOpticalEvidenceSessionLease(grant: $0)
            }
        } catch {
            fputs("Superconnect optical evidence launch rejected: \(error)\n", stderr)
            Darwin.exit(EX_CONFIG)
        }
        #if SC_INTERNAL_ROOT_TEST_ACCESS
        guard Bundle.main.bundleIdentifier == "com.superconnect.root",
              Bundle.main.object(forInfoDictionaryKey: "SuperconnectInternalTestAccess") as? Bool
                  == true else {
            fatalError("internal root test access requires the isolated bundle identity")
        }
        #else
        guard macStandardCompositionMarker() != 0 else {
            fatalError("standard product composition proof unavailable")
        }
        #endif
        let app = NSApplication.shared
        let delegate = AppDelegate(opticalEvidenceSessionLease: opticalEvidenceLease)
        app.delegate = delegate
        app.setActivationPolicy(.regular)   // Dock icon + main window (was .accessory/menu-bar-only)
        app.run()
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    // Created in applicationDidFinishLaunching (MainActor) — AppEnvironment is @MainActor because the
    // DeviceStore it owns is @MainActor (closes the discovery-state data race).
    private var env: AppEnvironment!
    private var statusItem: NSStatusItem!
    private var window: NSWindow!
    private var bag = Set<AnyCancellable>()
    private var wakeObserver: NSObjectProtocol?
    private var applicationActiveObserver: NSObjectProtocol?
    private var pendingCheckoutURLs = [URL]()
    private let shutdownCoordinator = AppShutdownCoordinator(totalDeadline: 1.5)
    private let opticalEvidenceSessionLease: MacOpticalEvidenceSessionLease?
    #if SC_MAC_PRIVATE_RECEIVER
    private var receiverNetworkObserver: MacPrivateReceiverNetworkObserver?
    private var receiverWirelessAdapter: MacPrivateReceiverWirelessServiceAdapter?
    #endif

    init(opticalEvidenceSessionLease: MacOpticalEvidenceSessionLease? = nil) {
        self.opticalEvidenceSessionLease = opticalEvidenceSessionLease
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        env = AppEnvironment(opticalEvidenceSessionLease: opticalEvidenceSessionLease)
        applicationActiveObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: NSApp,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.env?.commercialRuntimeDidBecomeActive()
            }
        }
        buildMainMenu()

        // Main window hosting the unified dashboard.
        #if !SC_MAC_PRIVATE_RECEIVER
        let dashboard = DashboardView(
            vm: env.viewModel,
            commercialAccess: env.commercialAccessViewModel
        )
        #else
        let dashboard = DashboardView(
            vm: env.viewModel,
            commercialAccess: env.commercialAccessViewModel,
            receiverModel: env.receiverViewModel,
            receiverMirrorPresenter: env.receiverMirrorPresenter
        )
        #endif
        let content = NSHostingController(rootView: dashboard)
        let win = NSWindow(contentViewController: content)
        win.title = AppWindowTitle.resolve(infoDictionary: Bundle.main.infoDictionary)
        win.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        #if SC_INTERNAL_ROOT_TEST_ACCESS
        // The root app now keeps the product home at desktop size. The phone stream owns a
        // separate mirror window so the main navigation never shrinks to the stream's portrait ratio.
        win.setContentSize(NSSize(width: 960, height: 680))
        win.minSize = NSSize(width: 720, height: 520)
        #else
        win.setContentSize(NSSize(width: 960, height: 680))
        win.minSize = NSSize(width: 720, height: 520)
        #endif
        win.center()
        win.setFrameAutosaveName("SuperconnectMain")
        win.isReleasedWhenClosed = false
        window = win
        win.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)

        // Menu-bar quick access + state glyph.
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem.button {
            button.image = NSImage(systemSymbolName: "display", accessibilityDescription: "Superconnect")
            button.image?.isTemplate = true
        }
        let statusMenu = NSMenu()
        let showItem = NSMenuItem(title: "显示主窗口", action: #selector(showWindow(_:)), keyEquivalent: "")
        showItem.target = self
        statusMenu.addItem(showItem)
        statusMenu.addItem(.separator())
        statusMenu.addItem(
            withTitle: "退出 Superconnect",
            action: #selector(NSApplication.terminate(_:)),
            keyEquivalent: "q"
        )
        statusItem.menu = statusMenu

        // Menu-bar glyph reflects whether ANY device is connected (#51 multi-session).
        #if !SC_MAC_PRIVATE_RECEIVER
        env.viewModel.$states
            .receive(on: RunLoop.main)
            .sink { [weak self] states in
                let anyConnected = states.values.contains { $0.isConnected }
                self?.updateStatusItem(connected: anyConnected)
            }
            .store(in: &bag)
        #else
        Publishers.CombineLatest(
            env.viewModel.$states,
            env.receiverViewModel.$presentation
        )
        .receive(on: RunLoop.main)
        .sink { [weak self] states, _ in
            let sourceConnected = states.values.contains { $0.isConnected }
            let receiverConnected = self?.env.receiverViewModel.isConnectionActive ?? false
            self?.updateStatusItem(connected: sourceConnected || receiverConnected)
        }
        .store(in: &bag)
        // No receiver capability exists until a verified legacy/internal all-device grant is
        // projected here. A downgrade tears down both the path observer and listener; upgrading
        // may rebuild a stopped service through AppEnvironment. Signed-v2 incoming directions stay
        // closed until the receiver has a trustworthy source-platform binding.
        env.entitlements.publisher
            .receive(on: RunLoop.main)
            .sink { [weak self] entitlements in
                self?.reconcileReceiverAccess(entitlements)
            }
            .store(in: &bag)
        env.receiverViewModel.$lifecycle
            .receive(on: RunLoop.main)
            .sink { [weak self] lifecycle in
                guard let self else { return }
                if lifecycle == .running {
                    self.startReceiverNetworkObserverIfNeeded()
                } else if lifecycle == .stopped,
                          self.env.entitlements.current.receiverRoleAuthorized {
                    self.env.startPrivateReceiver()
                }
            }
            .store(in: &bag)
        #endif

        // System WAKE → force every live link to rebuild. Across sleep the SCStream dies and the virtual
        // display is invalidated with no error surfaced, so the passive heartbeat is slow/blind to it.
        // Debounce ~1s so the GPU/display subsystem finishes re-enumerating before we recreate a virtual
        // display (else ScreenCapture can't find it in SCShareableContent).
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                self?.env.coordinator.reconnectAllForWake()
            }
        }

        if !pendingCheckoutURLs.isEmpty {
            let urls = pendingCheckoutURLs
            pendingCheckoutURLs.removeAll(keepingCapacity: false)
            consumeCheckoutURLs(urls)
        }
    }

    /// AppKit delivers URL-scheme returns through the application delegate. Hop to the main actor
    /// before handing the untrusted URL to the commercial owner; the owner parses it and performs
    /// the existing account-session, server-verification and device-proof exchange.
    func application(_ application: NSApplication, open urls: [URL]) {
        Task { @MainActor [weak self] in
            self?.consumeCheckoutURLs(urls)
        }
    }

    @MainActor
    private func consumeCheckoutURLs(_ urls: [URL]) {
        guard env != nil else {
            pendingCheckoutURLs.append(contentsOf: urls)
            return
        }
        for url in urls {
            env.commercialAccessViewModel.consumeCheckoutCallback(url)
        }
    }

    @objc private func showWindow(_ sender: Any?) {
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    /// Re-show the window when the Dock icon is clicked with no visible window.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if !hasVisibleWindows { window.makeKeyAndOrderFront(nil) }
        return true
    }

    @MainActor
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        switch beginShutdown(replyThrough: sender) {
        case .started, .alreadyRunning: return .terminateLater
        case .alreadyFinished: return .terminateNow
        }
    }

    @MainActor
    func applicationWillTerminate(_ notification: Notification) {
        // Usually already terminal after applicationShouldTerminate's bounded reply. This fallback
        // remains fire-and-forget for OS paths that deliver only willTerminate; it never waits here.
        _ = beginShutdown(replyThrough: nil)
    }

    @MainActor
    private func beginShutdown(replyThrough application: NSApplication?) -> AppShutdownStartResult {
        shutdownCoordinator.begin(
            stopImmediate: { [self] in
                if let wakeObserver {
                    NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver)
                    self.wakeObserver = nil
                }
                if let applicationActiveObserver {
                    NotificationCenter.default.removeObserver(applicationActiveObserver)
                    self.applicationActiveObserver = nil
                }
                bag.removeAll()
        #if SC_MAC_PRIVATE_RECEIVER
                receiverNetworkObserver?.stop()
                receiverNetworkObserver = nil
                receiverWirelessAdapter = nil
        #endif
                env.commercialAccessViewModel.shutdown()
                env.shutdownCommercialRuntime()
                env.store.stop()
            },
            takeDeferredWork: { [self] in
                var work = env.coordinator.takeShutdownWork()
        #if SC_MAC_PRIVATE_RECEIVER
                if let receiver = env.takePrivateReceiverShutdownWork() {
                    work.append(receiver)
                }
        #endif
                return work
            },
            completion: {
                guard let application else { return }
                DispatchQueue.main.async {
                    application.reply(toApplicationShouldTerminate: true)
                }
            }
        )
    }

    private func updateStatusItem(connected: Bool) {
        let name = connected ? "display.and.arrow.down" : "display"
        let image = NSImage(systemSymbolName: name, accessibilityDescription: "Superconnect")
        image?.isTemplate = true
        statusItem.button?.image = image
    }

    #if SC_MAC_PRIVATE_RECEIVER
    @MainActor
    private func reconcileReceiverAccess(_ entitlements: Entitlements) {
        guard entitlements.receiverRoleAuthorized else {
            receiverNetworkObserver?.stop()
            receiverNetworkObserver = nil
            receiverWirelessAdapter = nil
            env.stopPrivateReceiver()
            return
        }
        env.startPrivateReceiver()
        startReceiverNetworkObserverIfNeeded()
    }

    @MainActor
    private func startReceiverNetworkObserverIfNeeded() {
        guard receiverNetworkObserver == nil,
              env.receiverViewModel.lifecycle == .running,
              let service = env.receiverService else { return }
        let adapter = MacPrivateReceiverWirelessServiceAdapter(service: service)
        let observer = MacPrivateReceiverNetworkObserver { [weak adapter] event in
            DispatchQueue.main.async {
                adapter?.receive(event)
            }
        }
        receiverWirelessAdapter = adapter
        receiverNetworkObserver = observer
        observer.start()
    }
    #endif

    /// Minimal app menu so Cmd-Q / Hide work in a .regular (non-SwiftUI-lifecycle) app.
    private func buildMainMenu() {
        let mainMenu = NSMenu()
        let appItem = NSMenuItem()
        mainMenu.addItem(appItem)
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "隐藏 Superconnect", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(withTitle: "隐藏其他", action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h").keyEquivalentModifierMask = [.command, .option]
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "退出 Superconnect", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu

        let winItem = NSMenuItem()
        mainMenu.addItem(winItem)
        let winMenu = NSMenu(title: "窗口")
        winMenu.addItem(withTitle: "最小化", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        winMenu.addItem(withTitle: "缩放", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        winItem.submenu = winMenu

        NSApp.mainMenu = mainMenu
    }
}
