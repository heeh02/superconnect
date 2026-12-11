package com.superconnect.receiver

import com.superconnect.protocol.AuthCrypto

internal interface StandardSourceAuthCrypto {
    fun newEnrollmentKeyPair(): Pair<ByteArray, ByteArray>
    fun randomBytes(count: Int): ByteArray
    fun createProof(secret: ByteArray, localPeerId: String, peerId: String, nonce: ByteArray): ByteArray
    fun verifyProof(proof: ByteArray, secret: ByteArray, localPeerId: String,
                    peerId: String, nonce: ByteArray): Boolean
    fun derivePairKey(privateKey: ByteArray, peerPublicKey: ByteArray, salt: ByteArray): ByteArray
    fun openPairSecret(sealed: ByteArray, key: ByteArray, nonce: ByteArray): ByteArray
}

internal object AndroidStandardSourceAuthCrypto : StandardSourceAuthCrypto {
    override fun newEnrollmentKeyPair() = AuthCrypto.newEphemeralKeyPair()
    override fun randomBytes(count: Int) = AuthCrypto.randomBytes(count)
    override fun createProof(secret: ByteArray, localPeerId: String, peerId: String,
                             nonce: ByteArray) =
        AuthCrypto.createProof(secret, localPeerId, peerId, nonce)
    override fun verifyProof(proof: ByteArray, secret: ByteArray, localPeerId: String,
                             peerId: String, nonce: ByteArray) =
        AuthCrypto.verifyProof(proof, secret, peerId, localPeerId, nonce)
    override fun derivePairKey(privateKey: ByteArray, peerPublicKey: ByteArray, salt: ByteArray) =
        AuthCrypto.deriveEcdhKey(privateKey, peerPublicKey, salt)
    override fun openPairSecret(sealed: ByteArray, key: ByteArray, nonce: ByteArray) =
        AuthCrypto.open(sealed, key, nonce, AuthCrypto.PAIR_INFO)
}
