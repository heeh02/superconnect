package com.superconnect.receiver

internal data class ReceiverPresentationCopy(
    val phase: String,
    val headline: String,
    val detail: String,
    val automaticAction: String,
    val controlHint: String,
    val accessibility: String,
)

/** Localized, effect-free copy projection. It never drives listener, media, input, or recovery. */
internal fun receiverPresentationCopy(snapshot: ReceiverPresentationSnapshot): ReceiverPresentationCopy {
    val phase = when (snapshot.phase) {
        ReceiverPresentationPhase.Idle -> "未连接"
        ReceiverPresentationPhase.Listening -> "等待设备"
        ReceiverPresentationPhase.Authenticating -> "身份验证中"
        ReceiverPresentationPhase.AwaitingApproval -> "等待本机允许"
        ReceiverPresentationPhase.PreparingMedia -> "准备媒体链路"
        ReceiverPresentationPhase.AwaitingAnchor -> "等待可靠锚点"
        ReceiverPresentationPhase.Streaming -> "投屏中"
        ReceiverPresentationPhase.Recovering -> "自动恢复中"
        ReceiverPresentationPhase.Degraded -> "降级运行"
        ReceiverPresentationPhase.Failed -> "接收失败"
    }
    val headline = when (snapshot.phase) {
        ReceiverPresentationPhase.Idle -> "准备开始协同投屏"
        ReceiverPresentationPhase.Listening -> "等待设备连接"
        ReceiverPresentationPhase.Authenticating -> "正在验证连接设备"
        ReceiverPresentationPhase.AwaitingApproval -> "等待本机允许连接"
        ReceiverPresentationPhase.PreparingMedia -> "连接成功，正在准备画面"
        ReceiverPresentationPhase.AwaitingAnchor -> "正在等待首帧"
        ReceiverPresentationPhase.Streaming -> if (snapshot.control == ReceiverPresentationControl.Remote)
            "投屏与输入协作进行中" else "正在投屏 · 仅查看"
        ReceiverPresentationPhase.Recovering -> "正在自动恢复"
        ReceiverPresentationPhase.Degraded -> "连接仍可用，性能暂时受限"
        ReceiverPresentationPhase.Failed -> "接收端暂时不可用"
    }
    val detail = when (snapshot.phase) {
        ReceiverPresentationPhase.Listening -> if (snapshot.listenerReady) "接收服务已就绪。" else "正在启动接收服务。"
        ReceiverPresentationPhase.Authenticating -> "正在核对设备身份与会话凭据。"
        ReceiverPresentationPhase.AwaitingApproval -> "请确认设备名称，只允许你认识的设备。"
        ReceiverPresentationPhase.PreparingMedia -> "会话能力已确认，正在配置媒体链路。"
        ReceiverPresentationPhase.AwaitingAnchor -> if (snapshot.videoWidth > 0)
            "${snapshot.videoWidth}×${snapshot.videoHeight} · 解码器已就绪" else "解码器已就绪。"
        ReceiverPresentationPhase.Streaming -> if (snapshot.anchorPresented)
            "画面已由显示同步确认。" else "解码输出已就绪，等待显示同步确认。"
        ReceiverPresentationPhase.Recovering, ReceiverPresentationPhase.Degraded,
        ReceiverPresentationPhase.Failed -> reasonCopy(snapshot.reason)
        else -> "打开 Mac 端 Superconnect，选择这台设备。"
    }
    val action = actionCopy(snapshot.action)
    val control = when (snapshot.control) {
        ReceiverPresentationControl.Remote -> "控制已启用"
        ReceiverPresentationControl.Local -> "当前由本机控制"
        ReceiverPresentationControl.Arming -> "正在把输入控制交给远端"
        ReceiverPresentationControl.Releasing -> "正在安全释放远端输入"
        ReceiverPresentationControl.Unavailable -> "远端输入不可用"
    }
    return ReceiverPresentationCopy(phase, headline, detail, action, control,
        listOf(headline, detail, action).filter { it.isNotEmpty() }.joinToString("。"))
}

private fun reasonCopy(reason: ReceiverPresentationReason): String = when (reason) {
    ReceiverPresentationReason.WirelessEndpointChanged -> "无线网络已变化，正在重新绑定接收服务。"
    ReceiverPresentationReason.ListenerRetry, ReceiverPresentationReason.ListenerBindFailed ->
        "接收端口暂时不可用，系统会自动重试。"
    ReceiverPresentationReason.DecoderBacklog -> "解码队列短暂拥塞，正在等待新关键帧。"
    ReceiverPresentationReason.DecoderInputFailure -> "解码输入暂时不可用，正在重新锚定画面。"
    ReceiverPresentationReason.DecoderFatal -> "视频解码器异常，正在自动重建。"
    ReceiverPresentationReason.DecoderRebuildFailed -> "视频解码器重建失败，请断开后重连。"
    ReceiverPresentationReason.UdpFallback -> "低延迟链路不可用，画面将继续使用可靠传输。"
    ReceiverPresentationReason.SessionClosed -> "本次连接已关闭，接收端继续监听。"
    ReceiverPresentationReason.SessionFailed -> "设备验证或会话协商失败。"
    ReceiverPresentationReason.SoftwareVideoPath -> "当前使用兼容视频路径，画面仍可继续。"
    ReceiverPresentationReason.InputFailure -> "画面仍可继续，本机已收回输入控制。"
    ReceiverPresentationReason.ApprovalRejected -> "本机已拒绝本次连接。"
    ReceiverPresentationReason.None -> "链路正在重新建立稳定画面。"
}

private fun actionCopy(action: ReceiverPresentationAction): String = when (action) {
    ReceiverPresentationAction.None -> ""
    ReceiverPresentationAction.RebindWirelessListener -> "正在自动重新绑定无线监听"
    ReceiverPresentationAction.RetryListener -> "正在按退避策略自动重试监听"
    ReceiverPresentationAction.RequestAnchor -> "已自动请求可靠关键帧"
    ReceiverPresentationAction.RebuildDecoderAndRequestAnchor -> "正在重建解码器并请求可靠关键帧"
    ReceiverPresentationAction.FallBackToReliableTransport -> "正在自动切换到可靠传输"
    ReceiverPresentationAction.ResumeListening -> "接收端继续监听下一次连接"
}
