package com.superconnect.receiver

/** Immutable facts consumed by the read-only inspector. No presentation value drives runtime work. */
internal data class ReceiverSessionInspectorSource(
    val presentation: ReceiverPresentationSnapshot,
    val progress: ReceiverProgressSnapshot?,
)

internal data class ReceiverSessionInspectorCopy(
    val phase: String,
    val autoAction: String,
    val evidence: String,
    val bottleneck: String,
    val receiverComplete: String,
    val decoderSubmitted: String,
    val decoderOutput: String,
    val renderCalled: String,
    val presented: String,
)

/**
 * Projects the existing typed shell status and Rust-owned receiver progress snapshot. This function
 * never parses UI copy and never emits commands, so diagnostics cannot become a second state machine.
 */
internal fun receiverSessionInspector(
    presentation: ReceiverPresentationSnapshot,
    progress: ReceiverProgressSnapshot?,
): ReceiverSessionInspectorCopy {
    val evidence = matchingProgress(presentation, progress)
    val copy = receiverPresentationCopy(presentation)
    return ReceiverSessionInspectorCopy(
        phase = copy.phase,
        autoAction = copy.automaticAction.ifEmpty { "当前无自动恢复动作" },
        evidence = when {
            progress != null && progress.generation <= 0 -> "等待接收端证据 · 会话代际无效"
            evidence == null -> "等待接收端证据"
            else -> "实时接收端证据"
        },
        bottleneck = evidence?.let(::bottleneckCopy) ?: "尚未形成可归因的接收链路",
        receiverComplete = evidence.countCopy(0),
        decoderSubmitted = evidence.countCopy(1),
        decoderOutput = evidence.countCopy(2),
        renderCalled = evidence.countCopy(3),
        presented = evidence.countCopy(4),
    )
}

private fun matchingProgress(
    presentation: ReceiverPresentationSnapshot,
    progress: ReceiverProgressSnapshot?,
): ReceiverProgressSnapshot? {
    val sessionCanOwnEvidence = presentation.phase !in setOf(
        ReceiverPresentationPhase.Idle,
        ReceiverPresentationPhase.Listening,
        ReceiverPresentationPhase.Authenticating,
        ReceiverPresentationPhase.AwaitingApproval,
    )
    if (!sessionCanOwnEvidence || progress == null || progress.generation <= 0) return null
    if (progress.stageCounts.size != 5 || progress.stageCounts.any { it < 0 }) return null
    return progress
}

private fun ReceiverProgressSnapshot?.countCopy(index: Int): String =
    if (this == null || index !in stageCounts.indices) "—" else stageCounts[index].toString()

private fun bottleneckCopy(progress: ReceiverProgressSnapshot): String = when (progress.bottleneck) {
    ReceiverProgressBottleneck.None -> "各已观测阶段正常推进"
    ReceiverProgressBottleneck.AwaitingAnchor -> "首个滞后：等待可靠锚点"
    ReceiverProgressBottleneck.DecoderSubmit -> "首个滞后：解码提交${ageCopy(progress.bottleneckAgeUs)}"
    ReceiverProgressBottleneck.DecoderOutput -> "首个滞后：解码输出${ageCopy(progress.bottleneckAgeUs)}"
    ReceiverProgressBottleneck.RenderCalled -> "首个滞后：渲染调用${ageCopy(progress.bottleneckAgeUs)}"
    ReceiverProgressBottleneck.Presented -> "首个滞后：系统呈现${ageCopy(progress.bottleneckAgeUs)}"
    ReceiverProgressBottleneck.Fatal -> "首个异常：接收端致命错误"
}

private fun ageCopy(ageUs: Long): String {
    if (ageUs <= 0) return ""
    val tenthsOfMs = (ageUs + 50) / 100
    return " · ${tenthsOfMs / 10}.${tenthsOfMs % 10} ms"
}
