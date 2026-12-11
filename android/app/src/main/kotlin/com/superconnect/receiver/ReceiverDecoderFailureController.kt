package com.superconnect.receiver

/** Serializes bounded decoder-fatal recovery without owning the decoder or Activity UI. */
internal class ReceiverDecoderFailureController(
    private val lock: Any,
    private val maxAttempts: Int,
    private val isFinishing: () -> Boolean,
    private val runOnUiThread: ((() -> Unit) -> Unit),
    private val isCurrent: (VideoDecoder) -> Boolean,
    private val reset: (Boolean) -> Long,
    private val retry: () -> DecoderStart,
    private val recovered: () -> Unit,
    private val failed: () -> Unit,
    private val log: (String) -> Unit,
) {
    private var attempts = 0

    fun reset() { attempts = 0 }

    fun onFatal(source: VideoDecoder, reason: String) {
        runOnUiThread {
            if (isFinishing()) return@runOnUiThread
            val result: DecoderStart? = synchronized(lock) {
                if (!isCurrent(source)) null
                else if (attempts >= maxAttempts) {
                    log("decoder recovery exhausted: $reason")
                    reset(false)
                    DecoderStart.Failed
                } else {
                    attempts++
                    log("decoder fatal; recovery $attempts/$maxAttempts: $reason")
                    retry()
                }
            }
            when (result) {
                DecoderStart.Started -> recovered()
                DecoderStart.Failed -> failed()
                else -> Unit
            }
        }
    }
}
