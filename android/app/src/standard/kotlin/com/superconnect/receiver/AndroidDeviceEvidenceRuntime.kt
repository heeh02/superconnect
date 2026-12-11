package com.superconnect.receiver

import android.os.Process
import android.os.SystemClock
import android.util.Base64
import java.security.MessageDigest
import java.security.SecureRandom
import org.json.JSONArray
import org.json.JSONObject

internal data class AndroidDeviceEvidenceSourceFacts(
    val sessionGeneration: Long,
    val lifecycleGeneration: Long,
    val streamEpoch: Long,
    val inputPolicy: String,
    val localPeerIdSha256: String,
    val remotePeerIdSha256: String,
    val targetHostSha256: String,
    val targetPort: Int,
    val transportBindingSha256: String,
    val ledgerActive: Boolean,
    val ledgerFaulted: Boolean,
    val encoded: Long,
    val reliableSubmitted: Long,
    val auxiliarySubmitted: Long,
    val dropped: Long,
    val pending: Long,
)

/**
 * Same-process, read-only evidence sampler. It is reachable only through the nonexported STANDARD
 * projection service's Binder dump override; it never starts a session or manufactures counters.
 */
internal object AndroidDeviceEvidenceRuntime {
    private data class Sample(
        val atMs: Long,
        val receiver: ProductReceiverRuntimeFacts,
        val source: AndroidDeviceEvidenceSourceFacts,
    )

    private data class Run(val nonce: String, val samples: MutableList<Sample>)

    private val lock = Any()
    private val processStartedAtMs = SystemClock.elapsedRealtime()
    private val processInstanceSha256 = sha256(ByteArray(32).also(SecureRandom()::nextBytes))
    private var packageName = ""
    private var nextProviderToken = 1L
    private var receiverToken = 0L
    private var sourceToken = 0L
    private var receiverProvider: (() -> ProductReceiverRuntimeFacts?)? = null
    private var sourceProvider: (() -> AndroidDeviceEvidenceSourceFacts?)? = null
    private var run: Run? = null

    fun initialize(value: String) = synchronized(lock) {
        require(value.isNotBlank())
        if (packageName.isEmpty()) packageName = value else check(packageName == value)
    }

    fun registerReceiver(provider: () -> ProductReceiverRuntimeFacts?): Long =
        register(true, provider, null)

    fun registerSource(provider: () -> AndroidDeviceEvidenceSourceFacts?): Long =
        register(false, null, provider)

    fun unregisterReceiver(token: Long) = synchronized(lock) {
        if (token == receiverToken) {
            receiverToken = 0
            receiverProvider = null
            run = null
        }
    }

    fun unregisterSource(token: Long) = synchronized(lock) {
        if (token == sourceToken) {
            sourceToken = 0
            sourceProvider = null
            run = null
        }
    }

    /** Fixed dump protocol: `sc-device-evidence-v2 begin|sample|finish NONCE_HEX`. */
    fun dump(args: Array<out String>): String = synchronized(lock) {
        if (args.size != 3 || args[0] != COMMAND || !NONCE.matches(args[2])) {
            return@synchronized "ERROR protocol"
        }
        val nonce = args[2]
        when (args[1]) {
            "begin" -> begin(nonce)
            "sample" -> sample(nonce)
            "finish" -> finish(nonce)
            else -> "ERROR protocol"
        }
    }

    private fun register(
        receiver: Boolean,
        receiverValue: (() -> ProductReceiverRuntimeFacts?)?,
        sourceValue: (() -> AndroidDeviceEvidenceSourceFacts?)?,
    ): Long = synchronized(lock) {
        check(nextProviderToken < Long.MAX_VALUE)
        val token = nextProviderToken++
        if (receiver) {
            receiverToken = token
            receiverProvider = receiverValue
        } else {
            sourceToken = token
            sourceProvider = sourceValue
        }
        run = null
        token
    }

    private fun begin(nonce: String): String {
        val first = capture() ?: return "ERROR not-ready"
        if (!validSample(first)) return "ERROR invalid-facts"
        run = Run(nonce, mutableListOf(first))
        return "ACK begin"
    }

    private fun sample(nonce: String): String {
        val active = run ?: return "ERROR no-run"
        if (active.nonce != nonce) return "ERROR nonce"
        val next = capture() ?: return "ERROR not-ready"
        val previous = active.samples.last()
        val gap = next.atMs - previous.atMs
        if (gap !in 1..MAX_GAP_MS || !validSample(next) || !stable(previous, next) ||
            !nondecreasing(previous, next)) return "ERROR invalid-sample"
        active.samples += next
        return "ACK sample ${active.samples.size}"
    }

    private fun finish(nonce: String): String {
        val active = run ?: return "ERROR no-run"
        if (active.nonce != nonce) return "ERROR nonce"
        if (active.samples.size < MIN_SAMPLES ||
            active.samples.last().atMs - active.samples.first().atMs < MIN_WINDOW_MS ||
            !advanced(active.samples.first(), active.samples.last())) return "ERROR incomplete"
        val json = transcript(active)
        run = null
        val encoded = Base64.encodeToString(
            json.toByteArray(Charsets.UTF_8), Base64.URL_SAFE or Base64.NO_WRAP or Base64.NO_PADDING,
        )
        return "TRANSCRIPT $encoded"
    }

    private fun capture(): Sample? {
        val receiver = runCatching { receiverProvider?.invoke() }.getOrNull() ?: return null
        val source = runCatching { sourceProvider?.invoke() }.getOrNull() ?: return null
        return Sample(SystemClock.elapsedRealtime(), receiver, source)
    }

    private fun validSample(value: Sample): Boolean {
        val receiver = value.receiver
        val source = value.source
        val pipeline = listOf(
            receiver.receiverComplete, receiver.decoderSubmit, receiver.decoderOutput,
            receiver.renderCalled, receiver.presented,
        )
        val ledgerTerminal = source.reliableSubmitted + source.auxiliarySubmitted + source.dropped
        return value.atMs > 0 && receiver.sessionGeneration > 0 && receiver.decoderGeneration > 0 &&
            receiver.streamEpoch > 0 && receiver.activeOwnerCount == 1 &&
            pipeline.all { it >= 0 } && pipeline.zipWithNext().all { it.first >= it.second } &&
            receiver.presented > 0 && receiver.input.sessionGeneration == receiver.sessionGeneration &&
            receiver.input.captured >= receiver.input.forwarded && receiver.input.forwarded >= 0 &&
            source.sessionGeneration > 0 && source.lifecycleGeneration > 0 &&
            source.streamEpoch == receiver.streamEpoch && source.inputPolicy == VIEW_ONLY &&
            source.localPeerIdSha256 == receiver.localPeerIdSha256 &&
            source.remotePeerIdSha256 == receiver.localPeerIdSha256 &&
            receiver.remotePeerIdSha256 == source.localPeerIdSha256 &&
            receiver.localPeerIdSha256.matches(SHA256) &&
            receiver.remotePeerIdSha256.matches(SHA256) &&
            receiver.listenerOrigin in setOf("wired", "wireless") &&
            receiver.inputPolicy == VIEW_ONLY &&
            source.targetHostSha256.matches(SHA256) && source.targetPort in 1..65_535 &&
            source.transportBindingSha256.matches(SHA256) &&
            source.transportBindingSha256 == receiver.transportBindingSha256 &&
            receiver.input.captured == 0L && receiver.input.forwarded == 0L &&
            source.ledgerActive && !source.ledgerFaulted && source.encoded > 0 &&
            source.encoded == ledgerTerminal + source.pending &&
            receiver.receiverComplete <= source.reliableSubmitted
    }

    private fun stable(before: Sample, after: Sample): Boolean =
        before.receiver.sessionGeneration == after.receiver.sessionGeneration &&
            before.receiver.decoderGeneration == after.receiver.decoderGeneration &&
            before.receiver.streamEpoch == after.receiver.streamEpoch &&
            before.source.sessionGeneration == after.source.sessionGeneration &&
            before.source.lifecycleGeneration == after.source.lifecycleGeneration &&
            before.source.streamEpoch == after.source.streamEpoch &&
            before.source.inputPolicy == after.source.inputPolicy &&
            before.source.localPeerIdSha256 == after.source.localPeerIdSha256 &&
            before.source.remotePeerIdSha256 == after.source.remotePeerIdSha256 &&
            before.source.targetHostSha256 == after.source.targetHostSha256 &&
            before.source.targetPort == after.source.targetPort &&
            before.source.transportBindingSha256 == after.source.transportBindingSha256 &&
            before.receiver.localPeerIdSha256 == after.receiver.localPeerIdSha256 &&
            before.receiver.remotePeerIdSha256 == after.receiver.remotePeerIdSha256 &&
            before.receiver.transportBindingSha256 == after.receiver.transportBindingSha256 &&
            before.receiver.listenerOrigin == after.receiver.listenerOrigin &&
            before.receiver.inputPolicy == after.receiver.inputPolicy &&
            before.receiver.activeOwnerCount == after.receiver.activeOwnerCount

    private fun nondecreasing(before: Sample, after: Sample): Boolean {
        val left = counts(before)
        val right = counts(after)
        return left.indices.all { right[it] >= left[it] }
    }

    private fun advanced(first: Sample, last: Sample): Boolean =
        last.receiver.presented > first.receiver.presented &&
            last.source.encoded > first.source.encoded &&
            last.source.reliableSubmitted > first.source.reliableSubmitted

    private fun counts(value: Sample): List<Long> = with(value) {
        listOf(
            receiver.receiverComplete, receiver.decoderSubmit, receiver.decoderOutput,
            receiver.renderCalled, receiver.presented, receiver.input.captured,
            receiver.input.forwarded, source.encoded, source.reliableSubmitted,
            source.auxiliarySubmitted, source.dropped,
        )
    }

    private fun transcript(active: Run): String {
        val document = JSONObject()
            .put("contract", JSONObject().put("name", TRANSCRIPT).put("version", 2))
            .put("binding", bindingJson(active.samples.first()))
            .put("process", JSONObject()
                .put("packageName", packageName)
                .put("pid", Process.myPid())
                .put("processInstanceSha256", processInstanceSha256)
                .put("startedAtMonotonicMs", processStartedAtMs))
            .put("run", JSONObject()
                .put("endedAtMonotonicMs", active.samples.last().atMs)
                .put("nonce", active.nonce)
                .put("startedAtMonotonicMs", active.samples.first().atMs))
        val samples = JSONArray()
        active.samples.forEach { value -> samples.put(sampleJson(value)) }
        document.put("samples", samples)
        return canonical(document)
    }

    private fun bindingJson(value: Sample): JSONObject = JSONObject()
        .put("topology", TOPOLOGY)
        .put("sourceLocalPeerIdSha256", value.source.localPeerIdSha256)
        .put("sourceRemotePeerIdSha256", value.source.remotePeerIdSha256)
        .put("receiverLocalPeerIdSha256", value.receiver.localPeerIdSha256)
        .put("receiverRemotePeerIdSha256", value.receiver.remotePeerIdSha256)
        .put("sourceTargetHostSha256", value.source.targetHostSha256)
        .put("sourceTargetPort", value.source.targetPort)
        .put("sourceTransportBindingSha256", value.source.transportBindingSha256)
        .put("receiverTransportBindingSha256", value.receiver.transportBindingSha256)
        .put("receiverListener", value.receiver.listenerOrigin)
        .put("receiverInputPolicy", value.receiver.inputPolicy)
        .put("sourceSessionGeneration", value.source.sessionGeneration)
        .put("receiverSessionGeneration", value.receiver.sessionGeneration)
        .put("sourceLifecycleGeneration", value.source.lifecycleGeneration)
        .put("decoderGeneration", value.receiver.decoderGeneration)
        .put("streamEpoch", value.receiver.streamEpoch)

    private fun sampleJson(value: Sample): JSONObject = JSONObject()
        .put("atMonotonicMs", value.atMs)
        .put("generations", JSONObject()
            .put("decoder", value.receiver.decoderGeneration)
            .put("receiverSession", value.receiver.sessionGeneration)
            .put("sourceLifecycle", value.source.lifecycleGeneration)
            .put("sourceSession", value.source.sessionGeneration)
            .put("streamEpoch", value.receiver.streamEpoch))
        .put("input", JSONObject()
            .put("captured", value.receiver.input.captured)
            .put("forwarded", value.receiver.input.forwarded)
            .put("policy", value.source.inputPolicy)
            .put("required", false)
            .put("sessionGeneration", value.receiver.input.sessionGeneration))
        .put("owner", JSONObject().put("active", value.receiver.activeOwnerCount))
        .put("pipeline", JSONObject()
            .put("decoderOutput", value.receiver.decoderOutput)
            .put("decoderSubmit", value.receiver.decoderSubmit)
            .put("presented", value.receiver.presented)
            .put("presentedSource", PRESENTED_SOURCE)
            .put("receiverComplete", value.receiver.receiverComplete)
            .put("renderCalled", value.receiver.renderCalled))
        .put("senderLedger", JSONObject()
            .put("active", value.source.ledgerActive)
            .put("auxiliarySubmitted", value.source.auxiliarySubmitted)
            .put("dropped", value.source.dropped)
            .put("encoded", value.source.encoded)
            .put("faulted", value.source.ledgerFaulted)
            .put("pending", value.source.pending)
            .put("reliableSubmitted", value.source.reliableSubmitted))

    private fun canonical(value: Any?): String = when (value) {
        null, JSONObject.NULL -> "null"
        is JSONObject -> value.keys().asSequence().toList().sorted().joinToString(
            prefix = "{", postfix = "}", separator = ",",
        ) { key -> JSONObject.quote(key) + ":" + canonical(value.get(key)) }
        is JSONArray -> (0 until value.length()).joinToString(
            prefix = "[", postfix = "]", separator = ",",
        ) { canonical(value.get(it)) }
        is String -> JSONObject.quote(value)
        is Boolean, is Number -> value.toString()
        else -> error("unsupported evidence value")
    }

    private fun sha256(value: ByteArray): String =
        MessageDigest.getInstance("SHA-256").digest(value).joinToString("") { "%02x".format(it) }

    private const val COMMAND = "sc-device-evidence-v2"
    private const val TRANSCRIPT = "superconnect.android-app-transcript"
    private const val VIEW_ONLY = "view_only"
    private const val PRESENTED_SOURCE = "android.media.MediaCodec.OnFrameRenderedListener"
    private const val TOPOLOGY = "single-device-loopback"
    private const val MIN_WINDOW_MS = 5_000L
    private const val MAX_GAP_MS = 1_000L
    private const val MIN_SAMPLES = 6
    private val NONCE = Regex("^[0-9a-f]{64}$")
    private val SHA256 = Regex("^[0-9a-f]{64}$")
}
