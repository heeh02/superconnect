package com.superconnect.receiver

import java.io.File
import org.json.JSONObject

fun main() {
    val root = File(System.getProperty("superconnect.repo.root") ?: ".").canonicalFile
    val document = JSONObject(File(root,
        "shared/wire/control-envelope-v1-vectors.json").readText())
    val vectors = document.getJSONArray("vectors")
    check(vectors.length() == 53)
    repeat(vectors.length()) { index ->
        val vector = vectors.getJSONObject(index)
        val name = vector.getString("name")
        val source = vector.getString("json").toByteArray(Charsets.UTF_8)
        val event = ControlEnvelopeNative.decode(source)
        if (vector.getString("class") == "active") {
            val typed = checkNotNull(event) { name }
            check(typed.kind == vector.getInt("kind")) { name }
            fun identity(field: String, bit: Int, actual: Long) {
                if (vector.has(field)) {
                    check(typed.presence and bit != 0) { "$name missing $field" }
                    check(java.lang.Long.toUnsignedString(actual) == vector.getString(field)) {
                        "$name $field"
                    }
                } else {
                    check(typed.presence and bit == 0 && actual == 0L) { "$name unexpected $field" }
                }
            }
            identity("generation", ControlEnvelopeField.Generation, typed.generation)
            identity("operation", ControlEnvelopeField.Operation, typed.operation)
            identity("value0", ControlEnvelopeField.Value0, typed.value0)
        } else {
            check(event == null) { name }
        }
        source.fill(0)
    }
    val maximum = checkNotNull(ControlEnvelopeNative.decode(
        "{\"type\":\"capability\",\"capabilityEnvelope\":{\"kind\":\"offer\",\"generation\":\"18446744073709551615\",\"version\":1,\"capabilities\":\"65793\",\"offererRole\":\"host\",\"selectorRole\":\"receiver\",\"projection\":\"extend\",\"transport\":\"tcp\"}}".toByteArray()))
    check(maximum.generation == -1L && java.lang.Long.toUnsignedString(maximum.generation) ==
        "18446744073709551615")
    val text = checkNotNull(ControlEnvelopeNative.encodeText("你好"))
    check(String(text, Charsets.UTF_8) == "{\"type\":\"text\",\"text\":\"你好\"}")
    val version = checkNotNull(ControlEnvelopeNative.nativeEncodeError(
        ControlEnvelopeErrorReason.VersionMismatch))
    check(String(version, Charsets.UTF_8) ==
        "{\"type\":\"error\",\"code\":\"version_mismatch\",\"message\":\"version_mismatch\"}")
    val credential = checkNotNull(ControlEnvelopeNative.nativeEncodeSessionFatalError(4))
    check(String(credential, Charsets.UTF_8) ==
        "{\"type\":\"error\",\"reason\":\"credential_unavailable\",\"message\":\"credential_unavailable\"}")
    val pairing = checkNotNull(ControlEnvelopeNative.nativeEncodeSessionFatalError(11))
    check(String(pairing, Charsets.UTF_8).contains("pairing_rejected"))
    check(ControlEnvelopeNative.nativeEncodeSessionFatalError(9) == null)
    println("android_control_envelope_vectors_ok count=${vectors.length()}")
}
