package com.superconnect.receiver

/** Chinese Android mapping for generated PXV1 semantic keys; keys never appear in UI. */
internal fun receiverExperienceCopy(key: String): String = when (key) {
    ReceiverExperienceCopyKeys.devices -> "设备"
    ReceiverExperienceCopyKeys.settings -> "设备设置"
    ReceiverExperienceCopyKeys.sendThisDevice -> "投出本机"
    ReceiverExperienceCopyKeys.receiveScreen -> "接收画面"
    ReceiverExperienceCopyKeys.connect -> "建立安全连接"
    ReceiverExperienceCopyKeys.cancel -> "取消"
    ReceiverExperienceCopyKeys.stop -> "停止投屏"
    ReceiverExperienceCopyKeys.disconnect -> "停止投屏并断开连接"
    ReceiverExperienceCopyKeys.viewOnly -> "仅查看"
    ReceiverExperienceCopyKeys.available -> "可用"
    ReceiverExperienceCopyKeys.active -> "控制中"
    ReceiverExperienceCopyKeys.paused -> "控制已暂停"
    ReceiverExperienceCopyKeys.peerNotReady -> "对端暂未开启控制"
    ReceiverExperienceCopyKeys.invalidAddress -> "请输入有效的设备地址"
    ReceiverExperienceCopyKeys.invalidPort -> "请输入有效的端口"
    ReceiverExperienceCopyKeys.cancelled -> "本次共享未开始"
    ReceiverExperienceCopyKeys.againStart -> "再次请求系统授权并开始投屏"
    ReceiverExperienceCopyKeys.internalTesting -> "内部测试"
    ReceiverExperienceCopyKeys.fullscreen -> "进入全屏"
    ReceiverExperienceCopyKeys.exitFullscreen -> "退出全屏"
    ReceiverExperienceCopyKeys.restoreControls -> "显示控制面板"
    else -> key
}
