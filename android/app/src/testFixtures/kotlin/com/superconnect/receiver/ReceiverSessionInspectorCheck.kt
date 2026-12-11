package com.superconnect.receiver

fun main() {
    val waiting = receiverSessionInspector(presentation(ReceiverPresentationPhase.Listening), null)
    check(waiting.phase == "等待设备")
    check(waiting.evidence == "等待接收端证据")
    check(waiting.receiverComplete == "—" && waiting.presented == "—")

    val retired = receiverSessionInspector(
        presentation(ReceiverPresentationPhase.Listening), progressSnapshot())
    check(retired.evidence == "等待接收端证据" && retired.presented == "—")

    val invalid = receiverSessionInspector(
        presentation(ReceiverPresentationPhase.Streaming), progressSnapshot(generation = 0))
    check(invalid.evidence == "等待接收端证据 · 会话代际无效")
    check(invalid.bottleneck == "尚未形成可归因的接收链路")

    val active = receiverSessionInspector(
        presentation(ReceiverPresentationPhase.Streaming), progressSnapshot())
    check(active.phase == "投屏中" && active.autoAction == "当前无自动恢复动作")
    check(active.evidence == "实时接收端证据")
    check(active.receiverComplete == "41" && active.decoderSubmitted == "40")
    check(active.decoderOutput == "39" && active.renderCalled == "38" && active.presented == "37")
    check(active.bottleneck == "各已观测阶段正常推进")

    val recovering = receiverSessionInspector(
        presentation(ReceiverPresentationPhase.Recovering,
            ReceiverPresentationAction.RebuildDecoderAndRequestAnchor),
        progressSnapshot(phase = ReceiverProgressPhase.Recovering,
            bottleneck = ReceiverProgressBottleneck.DecoderOutput, bottleneckAgeUs = 12_500))
    check(recovering.phase == "自动恢复中")
    check(recovering.autoAction.contains("重建解码器"))
    check(recovering.bottleneck == "首个滞后：解码输出 · 12.5 ms")

    val awaiting = receiverSessionInspector(
        presentation(ReceiverPresentationPhase.AwaitingAnchor,
            ReceiverPresentationAction.RequestAnchor),
        progressSnapshot(phase = ReceiverProgressPhase.AwaitingAnchor,
            bottleneck = ReceiverProgressBottleneck.AwaitingAnchor))
    check(awaiting.autoAction == "已自动请求可靠关键帧")
    check(awaiting.bottleneck == "首个滞后：等待可靠锚点")

    val fatal = receiverSessionInspector(
        presentation(ReceiverPresentationPhase.Failed),
        progressSnapshot(phase = ReceiverProgressPhase.Fatal,
            bottleneck = ReceiverProgressBottleneck.Fatal))
    check(fatal.phase == "接收失败" && fatal.bottleneck == "首个异常：接收端致命错误")
    println("android_receiver_session_inspector_ok")
}

private fun presentation(
    phase: ReceiverPresentationPhase,
    action: ReceiverPresentationAction = ReceiverPresentationAction.None,
) = ReceiverPresentationSnapshot(
    phase, ReceiverPresentationControl.Local, ReceiverPresentationTone.Neutral,
    ReceiverPresentationReason.None, action, ReceiverPresentationReason.None,
    ReceiverPresentationAction.None, ReceiverProjection.Extend,
    ReceiverProgressPhase.AwaitingAnchor, ReceiverProgressBottleneck.AwaitingAnchor,
    0, if (phase.ordinal >= ReceiverPresentationPhase.PreparingMedia.ordinal) 9 else 0,
    0, 0, 0, 0, phase == ReceiverPresentationPhase.Listening,
    false, false, phase == ReceiverPresentationPhase.Streaming, false, false, true,
)

private fun progressSnapshot(
    generation: Long = 9,
    phase: ReceiverProgressPhase = ReceiverProgressPhase.Active,
    bottleneck: ReceiverProgressBottleneck = ReceiverProgressBottleneck.None,
    bottleneckAgeUs: Long = 0,
) = ReceiverProgressSnapshot(
    phase, 0, bottleneck, 2, 0, generation, 1_000,
    longArrayOf(41, 40, 39, 38, 37), longArrayOf(104, 103, 102, 101, 100),
    LongArray(4), LongArray(4), LongArray(9), 0, bottleneckAgeUs, 0, 0, 0,
)
