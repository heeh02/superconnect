import SuperconnectCore
import SuperconnectDesignSystem

/// Mac-localized projection of the shared PXV1 semantic keys. The keys stay stable across native
/// clients while this file owns normal Chinese copy; no generated file is edited or used as a UI
/// state machine.
enum MacReceiverExperienceCopy {
    static func text(_ key: ReceiverExperienceCopyKey) -> String {
        switch key {
        case .devices: "设备"
        case .settings: "设置"
        case .sendThisDevice: "投出本机"
        case .receiveScreen: "接收画面"
        case .connect: "连接"
        case .cancel: "取消"
        case .stop: "停止"
        case .disconnect: "断开连接"
        case .fullscreen: "全屏"
        case .exitFullscreen: "退出全屏"
        case .restoreControls: "显示控制栏"
        case .viewOnly: "仅查看"
        case .available: "可用"
        case .active: "正在控制"
        case .paused: "控制已暂停"
        case .peerNotReady: "对端暂未开启控制"
        case .invalidAddress: "请输入有效的设备地址"
        case .invalidPort: "请输入有效的端口"
        case .cancelled: "本次共享未开始"
        case .againStart: "再次开始"
        case .internalTesting: "内部测试"
        }
    }

    static func streamingMode(
        inputPolicy: CollaborationInputPolicy?,
        ownership: PortableInputOwnershipState
    ) -> String {
        inputPolicy == .remoteControl && ownership == .remote
            ? text(.active)
            : text(.viewOnly)
    }

    static func degradedMode(
        inputPolicy: CollaborationInputPolicy?,
        ownership: PortableInputOwnershipState
    ) -> String {
        inputPolicy == .remoteControl && ownership == .remote
            ? text(.paused)
            : text(.viewOnly)
    }

    static func controlToggleLabel(
        inputPolicy: CollaborationInputPolicy?,
        ownership: PortableInputOwnershipState
    ) -> String {
        guard inputPolicy == .remoteControl else { return text(.viewOnly) }
        return ownership == .remote ? text(.active) : "控制此设备"
    }
}
