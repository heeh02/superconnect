package com.superconnect.protocol

import com.superconnect.receiver.AuthWireNativeCheck
import java.util.Base64

private fun unhex(value: String): ByteArray = ByteArray(value.length / 2) {
    ((Character.digit(value[it * 2], 16) shl 4) or Character.digit(value[it * 2 + 1], 16)).toByte()
}

private fun b64(value: String): ByteArray = Base64.getDecoder().decode(value)

private fun assertBytes(expected: ByteArray, actual: ByteArray, label: String) {
    check(expected.contentEquals(actual)) { "$label mismatch" }
}

fun main() {
    val secret = unhex("000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f")
    val mac = "11111111-1111-4111-8111-111111111111"
    val tablet = "22222222-2222-4222-8222-222222222222"
    val nonceB64 = "AAcOFRwjKjE4P0ZNVFtiaXB3foWMk5qhqK+2vcTL0tk="
    val nonce = b64(nonceB64)
    val expectedProof = b64("YvfasQJ/ZRwOs2q1QqCaXtCVo87ir1iBOnWl32INL1w=")
    val proof = AuthCrypto.createProof(secret, mac, tablet, nonce)
    assertBytes(expectedProof, proof, "proof")
    check(AuthCrypto.verifyProof(proof, secret, mac, tablet, nonce))
    check(!AuthCrypto.verifyProof(proof, secret, tablet, mac, nonce))
    check(AuthCrypto.isValidPeerId(mac))
    check(!AuthCrypto.isValidPeerId("peer|delimiter"))
    check(!AuthNative.nativeValidatePeerId(byteArrayOf(0xc3.toByte(), 0x28)))

    val macScalar = unhex("000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f")
    val tabletScalar = unhex("202122232425262728292a2b2c2d2e2f303132333435363738393a3b3c3d3e3f")
    val macPublic = b64("BHpZMYCGDEA3yDwSdJhFyO4UJN0pf63LiV41glXSx9KyqMolWA8mJv5XkGL/G5n/kcJKDaBvsytb4gFIySSfVlA=")
    val tabletPublic = b64("BMZVnUFt+1avcU8UbZF8JKv4GLL7EhYEEpZJhIIwotJYsqbYLcbGc0zwkv+qn8AS8Q9wCNOVKgjVeX6F/qul2Xc=")
    assertBytes(macPublic, AuthNative.nativePublicFromPrivate(macScalar), "public key")
    val salt = b64("AAECAwQFBgcICQoLDA0ODw==")
    val expectedKey = unhex("595b8d0a0aebccdb07b6b1df3203e7f5bceab45c8c8993937950f5b335fe34a0")
    val macKey = AuthCrypto.deriveEcdhKey(macScalar, tabletPublic, salt)
    val tabletKey = AuthCrypto.deriveEcdhKey(tabletScalar, macPublic, salt)
    assertBytes(expectedKey, macKey, "ECDH/HKDF")
    assertBytes(macKey, tabletKey, "directional ECDH")

    val aeadNonce = b64("AAECAwQFBgcICQoL")
    val expectedSealed = b64("H97/RnMVhcr7ZWhNTHRwB6LhnKQYqU7Zysy1S6EdvysVWfeTjvnEPHMYz4kCo1Qh")
    val sealed = AuthCrypto.seal(secret, macKey, aeadNonce, AuthCrypto.PAIR_INFO)
    assertBytes(expectedSealed, sealed, "AES-GCM seal")
    assertBytes(secret, AuthCrypto.open(sealed, macKey, aeadNonce, AuthCrypto.PAIR_INFO), "AES-GCM open")
    try {
        AuthCrypto.open(sealed.copyOf().apply { this[lastIndex] = (last().toInt() xor 1).toByte() }, macKey, aeadNonce, AuthCrypto.PAIR_INFO)
        error("bad tag accepted")
    } catch (error: SecurityException) {
        check(error.message?.contains(secret.joinToString("") { "%02x".format(it) }) != true)
    }

    val (randomScalar, randomPublic) = AuthCrypto.newEphemeralKeyPair()
    assertBytes(AuthNative.nativePublicFromPrivate(randomScalar), randomPublic, "platform entropy/Rust public")
    AuthWireNativeCheck.run()
    println("Android active Rust auth parity: proof/P-256/HKDF/AES/peer-id passed")
}
