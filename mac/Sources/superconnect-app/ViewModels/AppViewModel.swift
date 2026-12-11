import Foundation
import Combine
import SuperconnectBaselineEntitlement
import SuperconnectCore

/// THE single seam between the SwiftUI views and the service layer. Exposes only what the
/// UI needs — the device list, the current selection, per-device de-jargoned `ConnectionState`,
/// and two actions. No Transport / Session / Producer / Process / encoder type ever appears in
/// its surface. Multiple devices can be connected at once (#51); each is connected/disconnected
/// independently. Auto-selects a sole device and retains healthy links across discovery flaps.
/// @MainActor: it subscribes to and reads the @MainActor DeviceStore directly; views are main anyway.
@MainActor
final class AppViewModel: ObservableObject {
    enum PrimaryDisplayNotice: Equatable {
        case promotionFailed
        case restorationFailed
    }

    @Published private(set) var devices: [Device] = []
    @Published var selectedDeviceID: String?
    /// Per-device connection state, keyed by `Device.id` (absent ⇒ `.idle`).
    @Published private(set) var states: [String: ConnectionState] = [:]
    /// Per-device stream telemetry, keyed by `Device.id`.
    @Published private(set) var telemetryByID: [String: SessionTelemetry] = [:]
    @Published private(set) var screenRecordingOK: Bool = false
    @Published private(set) var accessibilityOK: Bool = false
    /// Advisory, value-only explanation for the current bundle's permission identity. This never
    /// participates in connection authorization; the Apple preflight booleans above remain authoritative.
    @Published private(set) var permissionIdentityDiagnostics = SystemPermissions.identityDiagnostics(
        screenRecording: false,
        accessibility: false,
        applicationPath: Bundle.main.bundlePath
    )
    /// False until the user explicitly opts into nearby BLE pairing discovery. Reading this state
    /// never touches CoreBluetooth; the dashboard uses it to disable the one-shot action.
    @Published private(set) var bluetoothDiscoveryEnabled: Bool = false
    /// Commercial access projected at the composition root. The formal app starts locked; only a
    /// verified SC-LICENSE-v1 grant or exact v2 effective direction may make casting available.
    @Published private(set) var entitlements: Entitlements = .locked
    var commercialAccessAuthorized: Bool { entitlements.castingAuthorized }
    var commercialGrantLabel: String {
        #if SC_INTERNAL_ROOT_TEST_ACCESS
        return "内部测试访问"
        #else
        switch entitlements.commercialGrant {
        case .supporter: return "支持档 ¥28"
        case .allDevice: return "全设备 ¥68"
        case nil: return "待购买"
        }
        #endif
    }

    /// Advisory soft cap: at/above this many simultaneous links the detail view warns about
    /// performance, but connecting is never blocked (a perf-limited Mac runs N encode pipelines — #51).
    let softCap = 2

    /// Global encode bitrate (Mbps, 10–100), persisted across launches. Changing it retunes every
    /// live link immediately (the coordinator fans it out to all engines). The single user-adjustable
    /// encode setting; fps/codec stay caps-negotiated.
    @Published var bitrateMbps: Double = AppViewModel.loadBitrate() {
        didSet {
            UserDefaults.standard.set(bitrateMbps, forKey: AppViewModel.bitrateKey)
            coordinator.applyBitrate(Int(bitrateMbps))
        }
    }
    private static let bitrateKey = "sc.bitrateMbps"
    private static func loadBitrate() -> Double {
        let v = UserDefaults.standard.double(forKey: bitrateKey)
        return (v >= 10 && v <= 100) ? v : 50
    }

    /// User preference: route VIDEO over the Standard low-latency UDP path. The peer must also
    /// advertise UDP-video support, so toggling it never breaks a TCP-only session.
    @Published var lowLatencyEnabled: Bool = UserDefaults.standard.bool(forKey: "sc.lowLatencyEnabled") {
        didSet {
            UserDefaults.standard.set(lowLatencyEnabled, forKey: "sc.lowLatencyEnabled")
            coordinator.applyLowLatency(effectiveLowLatency)   // applies on the next (re)connect; gated by entitlement
        }
    }

    /// The Standard build includes this capability; peer negotiation still decides route activation.
    var lowLatencyAvailable: Bool { entitlements.lowLatency }

    /// What's actually fanned out to the engines: the user toggle ANDed with product capability.
    var effectiveLowLatency: Bool { lowLatencyEnabled && lowLatencyAvailable }

    /// Source topology for the next connection. Standard includes extension, mirror and primary.
    @Published var projectionMode: ProjectionMode = AppViewModel.loadProjectionMode() {
        didSet {
            UserDefaults.standard.set(projectionMode.rawValue, forKey: AppViewModel.projectionModeKey)
            if projectionMode == .mirror, let targetID = primaryDisplayTargetID {
                setPrimaryDisplayEnabled(false, for: targetID)
            }
        }
    }
    private static let projectionModeKey = "sc.projectionMode"
    private static func loadProjectionMode() -> ProjectionMode {
        guard let raw = UserDefaults.standard.string(forKey: projectionModeKey),
              let mode = ProjectionMode(rawValue: raw),
              mode != .primary else { return .extend }
        return mode
    }
    var mirrorAvailable: Bool {
        SessionIntentAuthorizer(entitlements: entitlements).capabilities.projectionModes.contains(.mirror)
    }
    /// A stale unsupported preference safely collapses to extension.
    var effectiveProjectionMode: ProjectionMode {
        projectionMode == .mirror && mirrorAvailable ? .mirror : .extend
    }

    /// Whether the receiving device may immediately return input to this Mac. `requestControl` is not
    /// exposed until the grant/revoke protocol is active, so a persisted future value fails closed to
    /// view-only. This axis is a safety choice, not an entitlement.
    @Published var inputPolicy: InputPolicy = AppViewModel.loadInputPolicy() {
        didSet {
            UserDefaults.standard.set(inputPolicy.rawValue, forKey: AppViewModel.inputPolicyKey)
            if inputPolicy == .remoteControl && !accessibilityOK { startPermissionPolling() }
        }
    }
    private static let inputPolicyKey = "sc.inputPolicy"
    private static func loadInputPolicy() -> InputPolicy {
        guard let raw = UserDefaults.standard.string(forKey: inputPolicyKey),
              let policy = InputPolicy(rawValue: raw),
              policy != .requestControl else { return .remoteControl }
        return policy
    }

    /// User preference: make the tablet the Mac's MAIN/PRIMARY display — for a monitor-less Mac
    /// (e.g. a Mac mini) the tablet becomes the one usable screen with the full desktop + menu bar, not
    /// just an extension. Persisted; gated by entitlement; restored when the link drops (HostConnection).
    /// Exactly one device may be the requested primary-display owner. Keeping identity instead of a
    /// global Bool prevents every device detail from claiming the same process-global display lease.
    @Published var primaryDisplayTargetID: String?
    @Published var primaryDisplayNotices: [String: PrimaryDisplayNotice] = [:]
    @Published var primaryDisplayStates: [String: PrimaryDisplayActivationState] = [:]
    static let primaryDisplayTargetKey = "sc.primaryDisplay.target"
    var primaryDisplayTargetsAwaitingDisable = Set<String>()
    /// Standard product capability gate.
    var primaryDisplayAvailable: Bool { entitlements.primaryDisplay }
    /// Fanned-out value: toggle ANDed with the fixed product capability.
    func effectivePrimaryDisplay(for deviceID: String) -> Bool {
        primaryDisplayTargetID == deviceID
            && primaryDisplayAvailable
            && effectiveProjectionMode != .mirror
    }

    /// Force H.264 encoding even when the tablet also offers HEVC. Compatibility escape hatch for the
    /// rare Android device whose HEVC decoder misbehaves (black/green frames). HostConnection reads the
    /// same key when it negotiates the codec, so the choice applies on the NEXT connect (codec is fixed
    /// at session build, unlike bitrate which retunes live). Default off = caps-negotiated (HEVC preferred).
    @Published var forceH264: Bool = UserDefaults.standard.bool(forKey: AppViewModel.forceH264Key) {
        didSet { UserDefaults.standard.set(forceH264, forKey: AppViewModel.forceH264Key) }
    }
    static let forceH264Key = "sc.forceH264"

    /// Launch the app at login (macOS Login Item, SMAppService). Source of truth is
    /// the OS status (read at init); the toggle reflects the user's intent and (un)registers on change.
    /// No entitlement gate — this is a plain convenience, not a paid perk.
    @Published var launchAtLoginEnabled: Bool = LoginItemService.intendedOn {
        didSet {
            LoginItemService.setEnabled(launchAtLoginEnabled)
            // Reconcile the toggle with OS truth: on a hard (un)register failure the OS state didn't change,
            // so snap the toggle back instead of leaving it stuck out of sync. `.requiresApproval` counts as
            // "on" (intendedOn). Compare-before-assign so this didSet can't recurse indefinitely.
            let truth = LoginItemService.intendedOn
            if truth != launchAtLoginEnabled { launchAtLoginEnabled = truth }
        }
    }
    /// True when macOS needs the user to re-approve the login item in System Settings (rare). The UI
    /// shows a hint instead of silently failing.
    var launchAtLoginNeedsApproval: Bool { LoginItemService.needsApproval }

    /// After launch, auto-connect to the last device the user connected. Persisted; default off.
    @Published var autoConnectEnabled: Bool = UserDefaults.standard.bool(forKey: "sc.autoConnectOnLaunch") {
        didSet { UserDefaults.standard.set(autoConnectEnabled, forKey: "sc.autoConnectOnLaunch") }
    }
    private let autoConnect = AutoConnectStore()
    // Auto-connect arming: retry a few times across discovery emissions (a headless boot may surface the
    // tablet — or `hdc` — before it's ready to accept, so the FIRST attempt can fail transiently), then
    // stop. Once the target is actually connected we latch OFF for the rest of the session so a later
    // MANUAL disconnect is never fought.
    private var autoConnectAttempts = 0
    private var autoConnectSucceeded = false
    private let maxAutoConnectAttempts = 5

    private let store: DeviceStore
    let coordinator: ConnectionCoordinator
    private let manualDiscovery: ManualDiscovery
    private let entitlementProvider: EntitlementProvider
    let preferenceStore: UserDefaults
    private let hostPermissions: HostPermissionDriver
    private let permissionPollingScheduler: PermissionPollingScheduler
    private var deviceListProjection = DeviceListProjection()
    private var bag = Set<AnyCancellable>()
    private var permTimer: (any PermissionPollingToken)?
    private var hasAppeared = false
    private var productRuntimeStarted = false

    init(
        store: DeviceStore,
        coordinator: ConnectionCoordinator,
        manual: ManualDiscovery,
        entitlements: EntitlementProvider,
        hostPermissions: HostPermissionDriver = .live,
        permissionPollingScheduler: PermissionPollingScheduler = .live,
        preferenceStore: UserDefaults = .standard
    ) {
        self.store = store
        self.coordinator = coordinator
        self.manualDiscovery = manual
        self.entitlementProvider = entitlements
        self.preferenceStore = preferenceStore
        self.hostPermissions = hostPermissions
        self.permissionPollingScheduler = permissionPollingScheduler
        self.entitlements = entitlements.current
        self.primaryDisplayTargetID = preferenceStore.string(
            forKey: AppViewModel.primaryDisplayTargetKey
        )
        store.$devices.receive(on: RunLoop.main).sink { [weak self] in self?.onDevices($0) }.store(in: &bag)
        store.$bluetoothDiscoveryEnabled.receive(on: RunLoop.main).sink { [weak self] in
            self?.bluetoothDiscoveryEnabled = $0
        }.store(in: &bag)
        coordinator.$states.receive(on: RunLoop.main).sink { [weak self] states in
            guard let self else { return }
            self.states = states
            self.refreshDeviceProjection()
            // Once the auto-connect target is actually up, stop auto-managing it for this session so a later
            // user-initiated disconnect isn't immediately re-grabbed ("never fight the user").
            if !self.autoConnectSucceeded, let id = self.autoConnect.target?.id, states[id]?.isConnected == true {
                self.autoConnectSucceeded = true
            }
        }.store(in: &bag)
        coordinator.$telemetry.receive(on: RunLoop.main).sink { [weak self] in self?.telemetryByID = $0 }.store(in: &bag)
        coordinator.$primaryDisplayStates.receive(on: RunLoop.main).sink { [weak self] states in
            self?.reconcilePrimaryDisplay(states)
        }.store(in: &bag)
        entitlements.publisher.receive(on: RunLoop.main).sink { [weak self] e in
            guard let self else { return }
            let previous = self.entitlements
            let wasAuthorized = previous.castingAuthorized
            self.entitlements = e
            let signedDirectionChanged = wasAuthorized
                && previous.effectiveDirectionCapabilities != e.effectiveDirectionCapabilities
            if !e.castingAuthorized {
                self.coordinator.disconnectAll()
                self.store.stop()
                self.permTimer?.invalidate()
                self.permTimer = nil
                self.productRuntimeStarted = false
            } else {
                if signedDirectionChanged { self.coordinator.disconnectAll() }
                if !wasAuthorized && self.hasAppeared {
                    self.startProductRuntimeIfAuthorized()
                }
            }
            if self.projectionMode == .mirror && !self.mirrorAvailable {
                self.projectionMode = .extend
            }
            // A tier change (purchase / restore / test grant) re-gates the perk: a downgrade disables
            // the UDP path, an upgrade enables it — applied on the next (re)connect, never live-switched.
            self.coordinator.applyLowLatency(self.effectiveLowLatency)
            if self.primaryDisplayAvailable,
               self.effectiveProjectionMode != .mirror,
               let targetID = self.primaryDisplayTargetID,
               let intent = self.authorizedProjectionIntent(mode: .primary) {
                self.coordinator.applyPrimaryDisplay(
                    true, preferredDeviceID: targetID, primaryIntent: intent
                )
            } else {
                self.coordinator.applyPrimaryDisplay(false)
            }
        }.store(in: &bag)
    }

    // Per-device lookups for the views.
    func state(for id: String) -> ConnectionState { states[id] ?? .idle }
    func telemetry(for id: String) -> SessionTelemetry? { telemetryByID[id] }
    func primaryDisplayState(for id: String) -> PrimaryDisplayActivationState {
        primaryDisplayStates[id] ?? .inactive
    }
    func isPrimaryDisplayEnabled(for id: String) -> Bool {
        effectivePrimaryDisplay(for: id)
    }
    func primaryDisplayNotice(for id: String) -> PrimaryDisplayNotice? {
        primaryDisplayNotices[id]
    }
    func isConnected(_ id: String) -> Bool { state(for: id).isConnected }
    func isBusy(_ id: String) -> Bool { state(for: id).isBusy }

    /// The name to show for a device: the real name reported in the handshake (e.g. "HUAWEI MatePad Pro")
    /// once connected, else the discovery name (hdc serial for wired, mDNS/BLE name for wireless).
    func displayName(for device: Device) -> String {
        if let n = telemetry(for: device.id)?.deviceName, !n.isEmpty { return n }
        return device.name
    }

    // Derived, read-only conveniences.
    var selectedDevice: Device? { devices.first { $0.id == selectedDeviceID } }
    /// Devices currently connected or connecting.
    var activeConnectionCount: Int { devices.reduce(0) { $0 + ((isConnected($1.id) || isBusy($1.id)) ? 1 : 0) } }
    /// True once the advisory soft cap is reached — the detail view shows a perf caption (non-blocking).
    var softCapReached: Bool { activeConnectionCount >= softCap }

    deinit { permTimer?.invalidate() }

    // Actions
    func onAppear() {
        hasAppeared = true
        startProductRuntimeIfAuthorized()
    }

    private func startProductRuntimeIfAuthorized() {
        guard commercialAccessAuthorized, !productRuntimeStarted else { return }
        productRuntimeStarted = true
        store.start()
        refreshPermissions()
        startPermissionPolling()
    }

    /// Poll permissions every 2s so the GUI flips after the user grants in System Settings;
    /// stops itself once both are granted (re-armed by requestPermissions).
    private func startPermissionPolling() {
        guard permTimer == nil else { return }
        permTimer = permissionPollingScheduler.schedule { [weak self] in
            Task { @MainActor [weak self] in self?.refreshPermissions() }
        }
    }

    func refreshPermissions() {
        let s = hostPermissions.readStatus()
        if screenRecordingOK != s.screenRecording { screenRecordingOK = s.screenRecording }
        if accessibilityOK != s.accessibility { accessibilityOK = s.accessibility }
        permissionIdentityDiagnostics = SystemPermissions.identityDiagnostics(
            screenRecording: s.screenRecording,
            accessibility: s.accessibility,
            applicationPath: Bundle.main.bundlePath,
            permissionObservationAuthority: s.authority
        )
        if requiredPermissionsReady { permTimer?.invalidate(); permTimer = nil }
    }

    /// Re-entering the source workspace is a read-only synchronization boundary. Permissions may
    /// have been revoked after polling stopped; refresh immediately and resume one timer only when
    /// the current intent still lacks a requirement. This never requests/reset permissions.
    func prepareSourceWorkspace() {
        guard commercialAccessAuthorized else { return }
        refreshPermissions()
        if !requiredPermissionsReady { startPermissionPolling() }
    }

    func requestPermissions() {
        guard commercialAccessAuthorized else { return }
        guard permissionIdentityDiagnostics.permissionObservationAuthority == .authoritative else { return }
        hostPermissions.requestHost(inputPolicy == .remoteControl)
        startPermissionPolling()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in self?.refreshPermissions() }
    }

    /// Safety net for "System Settings is enabled but capture preflight is still denied". This is a
    /// separate, explicit action because it revokes only this app's Screen Recording TCC row before
    /// requesting the current signed binary again.
    func regrantScreenRecording() {
        guard commercialAccessAuthorized else { return }
        hostPermissions.resetScreenRecording()
        startPermissionPolling()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in self?.refreshPermissions() }
    }

    /// User-triggered optional discovery. This is intentionally separate from host permissions and
    /// app startup because it is the only action allowed to prompt for macOS Bluetooth access.
    func enableBluetoothDiscovery() {
        guard commercialAccessAuthorized else { return }
        store.enableBluetoothDiscovery()
    }

    /// Safety net for the rare "Accessibility shows authorized but input injection is inert" (stale TCC):
    /// reset THIS app's grant + re-prompt so macOS re-evaluates the current binary, then re-poll status.
    func regrantAccessibility() {
        guard commercialAccessAuthorized else { return }
        hostPermissions.resetAccessibility()
        startPermissionPolling()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in self?.refreshPermissions() }
    }

    /// Selection just drives which detail pane is shown. Connecting a device no longer locks the
    /// sidebar, so the user can inspect another device while this one streams (#51).
    func select(_ id: String) {
        selectedDeviceID = id
    }

    /// Connect or disconnect THIS device, independently of the others.
    func toggleConnection(for device: Device) {
        if isConnected(device.id) || isBusy(device.id) {
            coordinator.disconnect(deviceID: device.id)
        } else {
            // .idle / .failed / .needsPermission / .blocked → (re)connect. A terminal engine failure
            // (pairing rejection, or a single-active-session block) leaves a stopped engine registered;
            // coordinator.connect is idempotent and would no-op, so drop the stale entry first.
            switch state(for: device.id) {
            case .failed, .blocked: coordinator.disconnect(deviceID: device.id)
            default: break
            }
            let requestedMode: ProjectionMode = effectivePrimaryDisplay(for: device.id)
                ? .primary
                : effectiveProjectionMode
            guard let authorizedIntent = authorizedProjectionIntent(mode: requestedMode) else { return }
            if requestedMode == .primary {
                // Register the explicit identity before engine construction so the coordinator can
                // bind `.primary` to this session and downgrade any unrelated primary intent.
                coordinator.applyPrimaryDisplay(
                    true, preferredDeviceID: device.id, primaryIntent: authorizedIntent
                )
            }
            coordinator.connect(device, as: .host, intent: authorizedIntent)
            coordinator.applyBitrate(Int(bitrateMbps))   // seed the new link with the current global bitrate
            coordinator.applyLowLatency(effectiveLowLatency)   // Supporter: seed the gated low-latency pref used at pipeline build.
            if requestedMode == .primary {
                coordinator.applyPrimaryDisplay(
                    true, preferredDeviceID: device.id, primaryIntent: authorizedIntent
                )
            }
            // Always record the last explicitly-connected device as the auto-connect target. It's only
            // ever READ when autoConnectEnabled is true (see onDevices), so persisting it unconditionally
            // is inert for users who never opt in — and it closes the "enable auto-connect AFTER connecting"
            // gap (the live device is already remembered the moment they flip the toggle on).
            autoConnect.remember(id: device.id, name: device.name)
        }
    }

    // MARK: - Manual wireless devices (mDNS-blocked fallback)

    /// True for a user-added wireless device (so the UI can offer "移除"). Auto-discovered devices
    /// (wired serials, mDNS) are not removable.
    func isManualWireless(_ id: String) -> Bool { id.hasPrefix("manual:") }

    /// Add a tablet by typed address: "192.168.1.5" (port 8888) or "192.168.1.5:9000".
    func addManualWirelessDevice(_ text: String) {
        let t = text.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty else { return }
        var host = t
        var port: UInt16 = 8888
        // Trailing ":port" → split it off (IPv4 only for the MVP; bare IPv6 isn't supported here).
        if let colon = t.lastIndex(of: ":"), let p = UInt16(t[t.index(after: colon)...]) {
            host = String(t[..<colon])
            port = p
        }
        manualDiscovery.add(host: host, port: port)
    }

    /// Remove a manual device — tearing down its link first if connected.
    func removeManualWirelessDevice(_ id: String) {
        coordinator.disconnect(deviceID: id)
        if selectedDeviceID == id { selectedDeviceID = nil }
        if autoConnect.target?.id == id { autoConnect.clear() }   // don't leave a removed device as the auto-connect target
        manualDiscovery.remove(id: id)
    }

    private func onDevices(_ discovered: [Device]) {
        deviceListProjection.updateDiscovered(discovered)
        refreshDeviceProjection()
    }

    private func refreshDeviceProjection() {
        devices = deviceListProjection.devices(managed: coordinator.managedDeviceSnapshots)
        let present = Set(devices.map(\.id))
        if selectedDeviceID == nil, devices.count == 1 {
            selectedDeviceID = devices[0].id                    // auto-select the only device
        }
        if let sel = selectedDeviceID, !present.contains(sel) {
            selectedDeviceID = devices.first?.id                // selected one vanished → reselect
        }
        // Auto-connect on launch: when the remembered device appears in discovery, connect it
        // (reuses the normal connect path → seeds bitrate/lowLatency/primaryDisplay). `onDevices` is the
        // reactive sink fired on every discovery emission, so this covers wired (hdc poll), mDNS, and
        // manual-IP alike — matching by id means we never dial a phantom. We retry across emissions (a
        // transient first-attempt failure on a cold headless boot must not strand the screen) up to a cap,
        // and stop for good once `autoConnectSucceeded` latches (see the states sink).
        if autoConnectEnabled, !autoConnectSucceeded, autoConnectAttempts < maxAutoConnectAttempts,
           let t = autoConnect.target,
           let dev = devices.first(where: { $0.id == t.id }),
           !isConnected(dev.id), !isBusy(dev.id) {
            autoConnectAttempts += 1
            toggleConnection(for: dev)
        }
    }
}
