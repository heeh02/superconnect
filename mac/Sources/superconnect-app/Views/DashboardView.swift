import SwiftUI
import SuperconnectDesignSystem
#if SC_MAC_PRIVATE_RECEIVER
import AppKit
#endif

/// The unified window root: a sidebar listing every discovered device + a detail pane for the
/// selected one. Binds only to `AppViewModel`; reuses StatusDot / TransportBadge / EmptyStateView.
/// Shaped for multi-device: several DIFFERENT tablets may be connected at once (#51); a
/// per-physical-tablet single-active rule blocks double-connecting ONE tablet (see docs/CONFLICTS.md).
struct DashboardView: View {
    @ObservedObject var vm: AppViewModel
    @ObservedObject var commercialAccess: CommercialAccessViewModel
    @State private var section: DashboardSection = .devices
    #if !SC_MAC_PRIVATE_RECEIVER
    @State private var workspaceFlow = DashboardWorkspaceFlow(initialWorkspace: .source)
    #else
    @State private var workspaceFlow = DashboardWorkspaceFlow()
    @State private var receiverFullscreen = false
    @State private var receiverHostingWindow: NSWindow?
    #endif
    #if SC_MAC_PRIVATE_RECEIVER
    @ObservedObject var receiverModel: MacPrivateReceiverViewModel
    @ObservedObject var receiverMirrorPresenter: MacPrivateReceiverMirrorWindowPresenter
    // All-device composition opens on the permission-free receiver workspace. Host permissions are
    // requested only after the user explicitly switches to the source workspace, so onboarding can
    // never trap the receiving path behind Screen Recording authorization.
    #endif
    @State private var newWirelessIP: String = ""

    var body: some View {
        Group {
            if vm.commercialAccessAuthorized {
                #if SC_MAC_PRIVATE_RECEIVER
                if receiverFullscreen && vm.entitlements.receiverRoleAuthorized {
                    MacPrivateReceiverWorkspace(
                        model: receiverModel,
                        isFullscreen: $receiverFullscreen,
                        hostingWindow: $receiverHostingWindow,
                        mirrorPresenter: receiverMirrorPresenter
                    )
                } else {
                    productDashboard
                }
                #else
                productDashboard
                #endif
            } else {
                CommercialAccessView(vm: commercialAccess)
            }
        }
        .background(SuperconnectTheme.canvas)
        #if SC_MAC_PRIVATE_RECEIVER
        .background(MacReceiverHostingWindowReader { window in
            if receiverHostingWindow !== window { receiverHostingWindow = window }
        })
        #endif
        .tint(SuperconnectTheme.accent)
        #if SC_MAC_PRIVATE_RECEIVER
        // Pairing approval belongs to the persistent app window, not to a mirror surface. It must
        // remain visible while the user is on Source, Settings, or the receiver landing page and
        // before the first decoded frame exists.
        .alert(
            "允许\(MacReceiverExperienceCopy.text(.receiveScreen))？",
            isPresented: receiverApprovalPresented
        ) {
            if let approval = receiverModel.approval {
                let approvalID = approval.id
                Button(MacReceiverExperienceCopy.text(.cancel), role: .cancel) {
                    receiverModel.resolveApproval(approvalID: approvalID, approved: false)
                }
                Button(MacReceiverExperienceCopy.text(.connect)) {
                    receiverModel.resolveApproval(approvalID: approvalID, approved: true)
                }
                    .keyboardShortcut(.defaultAction)
            }
        } message: {
            Text("设备请求把画面投到这台 Mac。请只允许你正在操作的可信设备。")
        }
        #endif
        #if SC_INTERNAL_ROOT_TEST_ACCESS
        .frame(
            minWidth: 720,
            maxWidth: .infinity,
            minHeight: 520,
            maxHeight: .infinity,
            alignment: .top
        )
        #else
        .frame(
            minWidth: 700,
            maxWidth: .infinity,
            minHeight: 460,
            maxHeight: .infinity,
            alignment: .top
        )
        #endif
        .onAppear { vm.onAppear() }
        #if SC_MAC_PRIVATE_RECEIVER
        .onChange(of: vm.entitlements.receiverRoleAuthorized) { _, authorized in
            if !authorized && receiverFullscreen {
                receiverFullscreen = false
                guard let receiverHostingWindow,
                      receiverHostingWindow.styleMask.contains(.fullScreen) else { return }
                DispatchQueue.main.async {
                    guard receiverHostingWindow.styleMask.contains(.fullScreen) else { return }
                    receiverHostingWindow.toggleFullScreen(nil)
                }
            }
        }
        #endif
    }

    private var productDashboard: some View {
        VStack(spacing: 0) {
            HStack {
                Picker("主导航", selection: $section) {
                    ForEach(DashboardSection.allCases, id: \.self) { value in
                        Label(value.title, systemImage: value.icon).tag(value)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 220)
                Spacer()
                #if SC_INTERNAL_ROOT_TEST_ACCESS
                Label(MacReceiverExperienceCopy.text(.internalTesting), systemImage: "wrench.and.screwdriver")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(SuperconnectTheme.accent)
                    .accessibilityIdentifier("internal-test-access")
                #else
                Button {
                    section = .settings
                } label: {
                    Label("账户设置", systemImage: "person.crop.circle")
                }
                .accessibilityIdentifier("commercial-account-settings")
                #endif
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            Divider()
            if section == .settings {
                SettingsView(vm: vm, commercialAccess: commercialAccess)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .layoutPriority(1)
            } else {
                #if SC_MAC_PRIVATE_RECEIVER
                if vm.entitlements.receiverRoleAuthorized {
                    workspacePicker
                    Divider()
                    if workspaceFlow.workspace == .receiver {
                        MacPrivateReceiverWorkspace(
                            model: receiverModel,
                            isFullscreen: $receiverFullscreen,
                            hostingWindow: $receiverHostingWindow,
                            mirrorPresenter: receiverMirrorPresenter
                        )
                    } else {
                        sourceWorkspace
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .layoutPriority(1)
                    }
                } else {
                    sourceWorkspace
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .layoutPriority(1)
                }
                #else
                sourceWorkspace
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .layoutPriority(1)
                #endif
            }
        }
    }

    private var sourceWorkspace: some View {
        GeometryReader { bounds in
            let sidebarWidth = min(300, max(220, bounds.size.width * 0.29))
            HStack(spacing: 0) {
                sidebar
                    .frame(width: sidebarWidth)
                    .frame(maxHeight: .infinity)
                    .background(SuperconnectTheme.sidebar)
                Divider()
                sourceDetail
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            .frame(width: bounds.size.width, height: bounds.size.height)
        }
    }

    @ViewBuilder
    private var sourceDetail: some View {
        if shouldPresentSourceOnboarding {
            sourceOnboarding
        } else if let device = vm.selectedDevice {
            DeviceDetailView(vm: vm, device: device)
        } else {
            placeholder
        }
    }

    /// The permission checklist can be taller than the detail pane at the product minimum window
    /// size. Own scrolling here so its title and escape actions remain reachable instead of SwiftUI
    /// vertically centering and clipping an oversized intrinsic view.
    private var sourceOnboarding: some View {
        ScrollView {
            OnboardingView(
                vm: vm,
                onDefer: { workspaceFlow.deferSourceOnboarding() },
                onReturnToReceiver: returnToReceiverAction
            )
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .defaultScrollAnchor(.top)
        .background(SuperconnectTheme.canvas)
        .accessibilityIdentifier("source-onboarding-scroll")
    }

    #if SC_MAC_PRIVATE_RECEIVER
    private var receiverApprovalPresented: Binding<Bool> {
        Binding(
            get: { receiverModel.approval != nil },
            // SwiftUI writes false while dismissing an alert after either button action. The
            // explicit Cancel/Escape action owns rejection; this setter must not race approval.
            set: { _ in }
        )
    }

    private var workspacePicker: some View {
        HStack(spacing: 12) {
            Label("当前方向", systemImage: "arrow.left.arrow.right")
                .font(.caption.weight(.semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            Spacer(minLength: 12)
            Picker("工作区", selection: Binding(
                get: { workspaceFlow.workspace },
                set: { workspace in
                    if workspace == .source { vm.prepareSourceWorkspace() }
                    workspaceFlow.select(workspace)
                }
            )) {
                ForEach(DashboardWorkspaceFlow.Workspace.allCases, id: \.self) { value in
                    Label(value.title, systemImage: value.icon).tag(value)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            #if SC_INTERNAL_ROOT_TEST_ACCESS
            .frame(width: 150)
            #else
            .frame(maxWidth: 380)
            #endif
        }
        .padding(.horizontal, SuperconnectTheme.padding)
        .padding(.vertical, 10)
        .background(SuperconnectTheme.sidebar)
    }
    #endif

    /// Inline first-run guidance. It deliberately is not a sheet: changing workspaces must never
    /// make the parent window modal or remove the user's close/quit path.
    private var shouldPresentSourceOnboarding: Bool {
        workspaceFlow.shouldPresentSourceOnboarding(
            hostReady: vm.hostReady,
            hasActiveSourceConnection: vm.devices.contains {
                vm.isConnected($0.id) || vm.isBusy($0.id)
            }
        )
    }

    private var returnToReceiverAction: (() -> Void)? {
        #if !SC_MAC_PRIVATE_RECEIVER
        nil
        #else
        guard vm.entitlements.receiverRoleAuthorized else { return nil }
        return { workspaceFlow.returnToReceiver() }
        #endif
    }

    @ViewBuilder private var sidebar: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "display").foregroundStyle(.tint)
                Text("设备").font(.headline)
                Spacer()
                Text(vm.commercialGrantLabel).font(.caption2).foregroundStyle(.secondary)
                StatusDot(state: aggregateState)
            }
            .padding(.horizontal, 14).padding(.vertical, 12)
            Divider()
            if vm.devices.isEmpty {
                EmptyStateView()
                Spacer(minLength: 0)
            } else {
                List(vm.devices, selection: Binding(
                    get: { vm.selectedDeviceID },
                    set: { if let id = $0 { vm.select(id) } }   // select only changes the detail pane (no connection side effect, #51)
                )) { device in
                    SidebarRow(device: device, name: vm.displayName(for: device), state: vm.state(for: device.id))
                        .contextMenu {
                            if vm.isManualWireless(device.id) {
                                Button("移除此无线设备", role: .destructive) {
                                    vm.removeManualWirelessDevice(device.id)
                                }
                            }
                        }
                }
                .listStyle(.sidebar)
            }
            Divider()
            addWirelessFooter
        }
    }

    /// Footer: add a device by IP for wireless connect (the mDNS-blocked fallback). Accepts
    /// "192.168.1.5" or "192.168.1.5:9000"; the device must have 「无线模式」 turned on.
    @ViewBuilder private var addWirelessFooter: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "wifi").foregroundStyle(.secondary).font(.caption)
                TextField("设备 IP（无线）", text: $newWirelessIP)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { submitWirelessIP() }
                Button("添加") { submitWirelessIP() }
                    .disabled(newWirelessIP.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            #if !SC_INTERNAL_ROOT_TEST_ACCESS
            Divider()
            Button {
                vm.enableBluetoothDiscovery()
            } label: {
                Label(
                    vm.bluetoothDiscoveryEnabled ? "蓝牙发现已开启" : "开启蓝牙发现（可选）",
                    systemImage: "antenna.radiowaves.left.and.right"
                )
            }
            .disabled(vm.bluetoothDiscoveryEnabled)
            Text("用于发现附近可配对设备；点击后 macOS 可能请求蓝牙权限。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            #endif
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
    }

    private func submitWirelessIP() {
        let text = newWirelessIP.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return }
        vm.addManualWirelessDevice(text)
        newWirelessIP = ""
    }

    /// Sidebar header dot: connected if ANY device is connected, busy if any is connecting.
    private var aggregateState: ConnectionState {
        if vm.devices.contains(where: { vm.isConnected($0.id) }) { return .connected }
        if vm.devices.contains(where: { vm.isBusy($0.id) }) { return .connecting }
        return .idle
    }

    private var placeholder: some View {
        let content = SourceDetailPlaceholderContent.resolve(hasDevices: !vm.devices.isEmpty)

        return VStack(spacing: 10) {
            Image(systemName: content.systemImage)
                .font(.system(size: 42))
                .foregroundStyle(.secondary)
            Text(content.title).font(.title3)
            Text(content.detail).font(.callout).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(SuperconnectTheme.canvas)
    }
}

struct SourceDetailPlaceholderContent: Equatable {
    let systemImage: String
    let title: String
    let detail: String

    static func resolve(hasDevices: Bool) -> Self {
        if hasDevices {
            return Self(
                systemImage: "sidebar.left",
                title: "选择一台设备",
                detail: "从左侧选择设备，查看状态并连接"
            )
        }
        return Self(
            systemImage: "cable.connector.horizontal",
            title: "连接一台设备",
            detail: "使用数据线连接，或在左下角输入设备 IP"
        )
    }
}

/// One slim sidebar row: live dot + name + wired/wireless badge.
private struct SidebarRow: View {
    let device: Device
    let name: String
    let state: ConnectionState

    var body: some View {
        HStack(spacing: 10) {
            StatusDot(state: state, size: 11)
            Text(name).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
            Spacer()
            TransportBadge(kind: device.transport, connected: state.isConnected)
        }
        .padding(.vertical, 4)
        .help(state.shortLabel)   // hover tooltip = one-word status
    }
}
