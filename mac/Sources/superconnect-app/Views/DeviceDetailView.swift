import SwiftUI
import SuperconnectCore
import SuperconnectDesignSystem

/// The detail pane for the selected device: header + connect control + (when connected) live
/// telemetry + a Permissions section (Screen Recording / Accessibility, with a grant button) +
/// read-only negotiated info. Reuses ConnectionToggle / AdvancedPanel / StatusDot / TransportBadge.
struct DeviceDetailView: View {
    @ObservedObject var vm: AppViewModel
    let device: Device

    private var deviceState: ConnectionState { vm.state(for: device.id) }
    private var isThisConnected: Bool { vm.isConnected(device.id) }
    private var deviceTelemetry: SessionTelemetry? { vm.telemetry(for: device.id) }
    private var sessionInspector: CollaborationSessionInspectorViewModel {
        CollaborationSessionInspectorViewModel(
            connection: deviceState,
            telemetry: deviceTelemetry)
    }

    /// Quality presets over the raw bitrate slider — friendlier than a number. 0=流畅(25) 1=高清(50)
    /// 2=极致(80) 3=自定义(any other slider value). Writes the existing `vm.bitrateMbps` only (View-layer).
    private var qualityPreset: Binding<Int> {
        Binding(
            get: {
                switch Int(vm.bitrateMbps) { case 25: return 0; case 50: return 1; case 80: return 2; default: return 3 }
            },
            set: { tag in
                switch tag { case 0: vm.bitrateMbps = 25; case 1: vm.bitrateMbps = 50; case 2: vm.bitrateMbps = 80; default: break }
            }
        )
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                header
                ConnectionToggle(vm: vm, device: device)

                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: 320, maximum: 560), spacing: 16, alignment: .top)],
                    alignment: .leading,
                    spacing: 16
                ) {
                GroupBox("投屏模式") {
                    VStack(alignment: .leading, spacing: 8) {
                        Picker("投屏模式", selection: $vm.projectionMode) {
                            Text("扩展屏").tag(ProjectionMode.extend)
                            Text("镜像主屏").tag(ProjectionMode.mirror)
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        Text(vm.projectionMode == .mirror
                             ? "显示 Mac 当前主屏内容；Windows/设备键鼠仍可反向控制 Mac。"
                             : "创建独立的 Mac 扩展桌面，接收设备作为额外屏幕。")
                            .font(.caption).foregroundStyle(.tertiary)
                        Text("模式切换在下次连接生效。")
                            .font(.caption).foregroundStyle(.tertiary)
                        Divider()
                        Text("协同权限").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        Picker("协同权限", selection: $vm.inputPolicy) {
                            Text("仅查看").tag(InputPolicy.viewOnly)
                            Text("允许控制 Mac").tag(InputPolicy.remoteControl)
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        Text(vm.inputPolicy == .remoteControl
                             ? "接收设备的触控、键盘和鼠标可回传；本机始终保留断开与控制权。"
                             : "只发送画面，不创建输入注入器，也不需要辅助功能权限。")
                            .font(.caption).foregroundStyle(.tertiary)
                        if vm.inputPolicy == .remoteControl && !vm.accessibilityOK {
                            Label("允许控制需要辅助功能权限", systemImage: "exclamationmark.triangle.fill")
                                .font(.caption).foregroundStyle(.orange)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
                }

                // 画质 / 码率 — always visible so it can be set before connecting; persists + retunes
                // a live stream immediately, or applies on the next connect.
                GroupBox("画质") {
                    VStack(alignment: .leading, spacing: 6) {
                        Picker("画质预设", selection: qualityPreset) {
                            Text("流畅").tag(0)
                            Text("高清").tag(1)
                            Text("极致").tag(2)
                            Text("自定义").tag(3)
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        HStack {
                            Text("码率").foregroundStyle(.secondary)
                            Spacer()
                            Text("\(Int(vm.bitrateMbps)) Mbps")
                        }
                        Slider(value: $vm.bitrateMbps, in: 10...100, step: 5)
                        if isThisConnected, let t = deviceTelemetry, t.actualMbps > 0 {
                            HStack {
                                Text("实际输出").foregroundStyle(.secondary)
                                Spacer()
                                Text("\(t.actualMbps) Mbps").monospacedDigit()
                            }
                        }
                        Text("越高越清晰、越占带宽。连接时拖动实时生效；未连接时的设置会在连接后应用。")
                            .font(.caption).foregroundStyle(.tertiary)
                        // UDP video is a wireless-only transport choice. Hiding it on a wired card
                        // prevents the global preference from implying that an HDC/TCP session can
                        // become UDP (the service layer independently enforces the same boundary).
                        if device.transport == .wireless {
                            Divider()
                            Toggle("低延迟模式（UDP）", isOn: $vm.lowLatencyEnabled)
                            Text("视频走无线 UDP 通道以降低延迟。切换在下次连接生效。")
                                .font(.caption).foregroundStyle(.tertiary)
                        }
                        Divider()
                        Toggle(
                            "作为 Mac 主屏幕（无显示器 Mac mini）",
                            isOn: Binding(
                                get: { vm.isPrimaryDisplayEnabled(for: device.id) },
                                set: { vm.setPrimaryDisplayEnabled($0, for: device.id) }
                            )
                        )
                            .disabled(vm.projectionMode == .mirror)
                        primaryDisplayCaption
                        Divider()
                        Toggle("强制 H.264（兼容模式）", isOn: $vm.forceH264)
                        Text("个别安卓设备的 HEVC 解码异常（黑屏/花屏）时开启；默认自动协商（优先 HEVC）。切换在下次连接生效。")
                            .font(.caption).foregroundStyle(.tertiary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
                }

                // Launch at login + auto-connect can make a headless Mac mini usable after login.
                GroupBox("开机") {
                    VStack(alignment: .leading, spacing: 6) {
                        Toggle("登录时自动启动 Superconnect", isOn: $vm.launchAtLoginEnabled)
                        if vm.launchAtLoginNeedsApproval {
                            Text("需在「系统设置 › 通用 › 登录项」中允许 Superconnect。")
                                .font(.caption).foregroundStyle(.orange)
                        } else {
                            Text("开机登录后自动打开本应用（无需手动启动）。")
                                .font(.caption).foregroundStyle(.tertiary)
                        }
                        Divider()
                        Toggle("启动后自动连接上次设备", isOn: $vm.autoConnectEnabled)
                        Text("应用启动后自动连接你上次连接的设备，无需点击。无显示器的 Mac mini 配合上方「作为 Mac 主屏幕」+ 系统「自动登录」即可开机即用。")
                            .font(.caption).foregroundStyle(.tertiary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
                }

                standardCapabilities

                CollaborationSessionInspectorView(model: sessionInspector)

                if isThisConnected, let t = deviceTelemetry {
                    GroupBox("画面") { AdvancedPanel(telemetry: t).padding(6) }
                }

                GroupBox("权限") {
                    VStack(alignment: .leading, spacing: 8) {
                        permRow("屏幕录制", vm.permissionIdentityDiagnostics.screenRecording)
                        permRow("辅助功能（允许控制时需要）", vm.permissionIdentityDiagnostics.accessibility)
                        PermissionIdentityNotice(diagnostics: vm.permissionIdentityDiagnostics)
                        if vm.canRequestHostPermissions {
                            Button(
                                vm.permissionIdentityDiagnostics.screenRecording == .granted
                                    ? "授予辅助功能权限 / 打开系统设置"
                                    : "授予屏幕录制权限 / 打开“录屏与系统录音”"
                            ) { vm.requestPermissions() }
                                .controlSize(.small)
                        }
                        Text(vm.inputPolicy == .viewOnly
                             ? "仅查看只要求屏幕录制；辅助功能不会阻止连接。更多权限排查请到 设置 → 连接帮助。"
                             : "允许控制还需要辅助功能权限；若已授权仍无效，请到 设置 → 连接帮助进行末级重置。")
                            .font(.caption).foregroundStyle(.tertiary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
                }

                GroupBox("连接信息") {
                    VStack(alignment: .leading, spacing: 6) {
                        infoRow("传输", device.transport == .wired ? "有线 (USB)" : "无线")
                        infoRow("画面", deviceTelemetry.map { "\($0.resolution) · \($0.codec.uppercased())" } ?? "连接后显示")
                        Text("分辨率 / 刷新率 / 编码由 Mac 与设备自动协商；码率可在「高级信息」中实时调节。")
                            .font(.caption).foregroundStyle(.tertiary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
                }
                }

                Spacer(minLength: 0)
            }
            .padding(24)
            .frame(maxWidth: 1180, alignment: .topLeading)
            .frame(maxWidth: .infinity, alignment: .top)
        }
        .background(SuperconnectTheme.canvas)
        .groupBoxStyle(SuperconnectCardStyle())
        .frame(maxWidth: .infinity, alignment: .top)
        .navigationTitle(vm.displayName(for: device))
    }

    @ViewBuilder
    private var primaryDisplayCaption: some View {
        switch vm.primaryDisplayNotice(for: device.id) {
        case .promotionFailed:
            Text("macOS 未能切换主显示器，开关已自动关闭；当前投屏仍可继续使用。")
                .font(.caption).foregroundStyle(.orange)
        case .restorationFailed:
            Text("macOS 尚未恢复原显示器。开关保持开启，请再次关闭以重试恢复。")
                .font(.caption).foregroundStyle(.orange)
        case nil:
            Text("把设备设为 Mac 的主显示器（菜单栏 + 完整桌面）。关闭开关或结束连接时会尝试恢复原显示器。")
                .font(.caption).foregroundStyle(.tertiary)
        }
    }

    private var header: some View {
        HStack(spacing: 14) {
            Image(systemName: "ipad.landscape").font(.system(size: 32)).foregroundStyle(.tint)
            VStack(alignment: .leading, spacing: 5) {
                Text(vm.displayName(for: device)).font(.title2).fontWeight(.semibold)
                HStack(spacing: 8) {
                    StatusDot(state: deviceState)
                    Text(stateText).font(.subheadline).foregroundStyle(.secondary)
                    TransportBadge(kind: device.transport, connected: deviceState.isConnected)
                }
            }
            Spacer()
        }
    }

    private var standardCapabilities: some View {
        GroupBox("正式版能力") {
            Text("包含有线与无线投屏、扩展/镜像/主显示器、低延迟 UDP 与输入回传。Mac 通过官网一次性授权；邮箱验证码只证明账号控制权，服务端签发的设备授权才会解锁投屏。")
                .font(.caption).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(8)
        }
    }

    private var stateText: String {
        switch deviceState {
        case .connected:       return "已连接 · 投屏中"
        case .connecting:      return "连接中…"
        case .waitingForDevice: return "等待设备…"
        case .needsPermission: return "需要权限"
        case .failed:          return "连接失败"
        case .blocked:         return "已被占用"
        case .idle:            return "未连接"
        }
    }

    private func permRow(_ label: String, _ state: PermissionIdentityState) -> some View {
        HStack(spacing: 8) {
            Image(systemName: state.isGranted
                  ? "checkmark.circle.fill"
                  : state == .unknown ? "questionmark.circle" : "exclamationmark.triangle.fill")
                .foregroundStyle(state.isGranted ? Color.green : state.statusColor)
            Text(label)
            Spacer()
            Text(state.statusText).foregroundStyle(state.statusColor)
        }
    }

    private func infoRow(_ label: String, _ value: String) -> some View {
        HStack { Text(label).foregroundStyle(.secondary); Spacer(); Text(value) }
    }
}
