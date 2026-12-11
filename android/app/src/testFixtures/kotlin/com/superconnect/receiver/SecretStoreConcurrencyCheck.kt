package com.superconnect.receiver

import android.content.SharedPreferences
import java.lang.reflect.Proxy
import java.util.Base64
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicReference
import kotlin.concurrent.thread

private class RacingPreferences {
    private val values = ConcurrentHashMap<String, String>()
    private val simultaneousEmptyReads = CountDownLatch(2)

    val shared: SharedPreferences = Proxy.newProxyInstance(
        SharedPreferences::class.java.classLoader,
        arrayOf(SharedPreferences::class.java),
    ) { _, method, arguments ->
        val args = arguments ?: emptyArray()
        when (method.name) {
            "getString" -> {
                val key = args[0] as String
                val current = values[key]
                if (key == PEER && current == null) {
                    simultaneousEmptyReads.countDown()
                    simultaneousEmptyReads.await(250, TimeUnit.MILLISECONDS)
                }
                current ?: args[1]
            }
            "getAll" -> HashMap(values)
            "contains" -> values.containsKey(args[0] as String)
            "edit" -> editor()
            "registerOnSharedPreferenceChangeListener",
            "unregisterOnSharedPreferenceChangeListener" -> null
            else -> args.lastOrNull()
        }
    } as SharedPreferences

    private fun editor(): SharedPreferences.Editor {
        val puts = linkedMapOf<String, String>()
        val removals = linkedSetOf<String>()
        var clear = false
        return Proxy.newProxyInstance(
            SharedPreferences.Editor::class.java.classLoader,
            arrayOf(SharedPreferences.Editor::class.java),
        ) { proxy, method, arguments ->
            val args = arguments ?: emptyArray()
            when (method.name) {
                "putString" -> {
                    puts[args[0] as String] = args[1] as String
                    proxy
                }
                "remove" -> {
                    removals += args[0] as String
                    proxy
                }
                "clear" -> {
                    clear = true
                    proxy
                }
                "commit", "apply" -> {
                    if (clear) values.clear()
                    removals.forEach(values::remove)
                    values.putAll(puts)
                    if (method.name == "commit") true else null
                }
                else -> proxy
            }
        } as SharedPreferences.Editor
    }

    companion object { const val PEER = "shared-receiver" }
}

private fun secretStore(prefs: SharedPreferences) = SecretStore(
    prefs = prefs,
    encodeSecret = { Base64.getEncoder().encodeToString(it) },
    decodeSecret = { Base64.getDecoder().decode(it) },
)

private fun temporaryPlaintextCopiesAreAlwaysZeroized() {
    val prefs = RacingPreferences()
    val encodingInputs = mutableListOf<ByteArray>()
    val decodedPlaintexts = mutableListOf<ByteArray>()
    val store = SecretStore(
        prefs = prefs.shared,
        encodeSecret = { input ->
            encodingInputs += input
            Base64.getEncoder().encodeToString(input)
        },
        decodeSecret = { encoded ->
            Base64.getDecoder().decode(encoded).also(decodedPlaintexts::add)
        },
    )
    val secret = ByteArray(32) { 0x5a }
    check(store.storeIfAbsent(secret, RacingPreferences.PEER) == PairSecretWriteResult.Inserted)
    check(secret.all { it == 0x5a.toByte() }) { "SecretStore mutated its caller-owned input" }
    check(encodingInputs.single().all { it == 0.toByte() }) {
        "SecretStore retained its encoder plaintext copy"
    }
    check(decodedPlaintexts.all { value -> value.all { it == 0.toByte() } }) {
        "SecretStore retained its persisted verification plaintext"
    }

    val returned = checkNotNull(store.secret(RacingPreferences.PEER))
    check(returned.contentEquals(secret) && returned.any { it != 0.toByte() })
    check(decodedPlaintexts.all { value -> value.all { it == 0.toByte() } }) {
        "SecretStore retained its decoder plaintext after returning a caller-owned copy"
    }
    returned.fill(0)

    val conflict = ByteArray(32) { 0x6b }
    check(store.storeIfAbsent(conflict, RacingPreferences.PEER) == PairSecretWriteResult.Conflict)
    check(decodedPlaintexts.all { value -> value.all { it == 0.toByte() } }) {
        "SecretStore retained the existing plaintext on conflict"
    }

    var rejectedInput: ByteArray? = null
    val failing = SecretStore(
        prefs = RacingPreferences().shared,
        encodeSecret = { input -> rejectedInput = input; error("synthetic encoder failure") },
        decodeSecret = { null },
    )
    check(failing.storeIfAbsent(secret, RacingPreferences.PEER) == PairSecretWriteResult.Unavailable)
    check(checkNotNull(rejectedInput).all { it == 0.toByte() }) {
        "SecretStore did not zeroize its encoder input on exception"
    }
    secret.fill(0); conflict.fill(0)
}

fun main() {
    temporaryPlaintextCopiesAreAlwaysZeroized()
    val prefs = RacingPreferences()
    val firstStore = secretStore(prefs.shared)
    val secondStore = secretStore(prefs.shared)
    val firstSecret = ByteArray(32) { 0x11 }
    val secondSecret = ByteArray(32) { 0x22 }
    val start = CountDownLatch(1)
    val ready = CountDownLatch(2)
    val firstResult = AtomicReference<PairSecretWriteResult>()
    val secondResult = AtomicReference<PairSecretWriteResult>()

    val first = thread(name = "sc-secret-store-first") {
        ready.countDown(); start.await()
        firstResult.set(firstStore.storeIfAbsent(firstSecret, RacingPreferences.PEER))
    }
    val second = thread(name = "sc-secret-store-second") {
        ready.countDown(); start.await()
        secondResult.set(secondStore.storeIfAbsent(secondSecret, RacingPreferences.PEER))
    }
    check(ready.await(1, TimeUnit.SECONDS))
    start.countDown()
    first.join(2_000); second.join(2_000)
    check(!first.isAlive && !second.isAlive) { "SecretStore writers did not terminate" }

    val results = listOf(firstResult.get(), secondResult.get())
    check(results.count { it == PairSecretWriteResult.Inserted } == 1)
    check(results.count { it == PairSecretWriteResult.Conflict } == 1)
    val winningSecret = if (firstResult.get() == PairSecretWriteResult.Inserted) {
        firstSecret
    } else {
        secondSecret
    }
    val firstPersisted = firstStore.secret(RacingPreferences.PEER)
    val secondPersisted = secondStore.secret(RacingPreferences.PEER)
    try {
        check(firstPersisted?.contentEquals(winningSecret) == true)
        check(secondPersisted?.contentEquals(winningSecret) == true)
    } finally {
        firstPersisted?.fill(0); secondPersisted?.fill(0)
    }
    println("ok: two SecretStore owners preserve process-wide insert-once conflict semantics")
}
