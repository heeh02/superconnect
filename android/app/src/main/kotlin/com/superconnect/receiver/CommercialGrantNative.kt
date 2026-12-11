package com.superconnect.receiver

internal data class CommercialVerifiedGrant(
    val grant: CommercialRuntimeGrant,
    val offlineGrace: Boolean,
    val issuedAtSeconds: Long,
    val expiresAtSeconds: Long,
    val graceUntilSeconds: Long,
    val version: Long,
)

internal object CommercialGrantNative {
    init { System.loadLibrary("superconnect_wire") }

    fun verify(
        token: ByteArray,
        publicKeySEC1: ByteArray,
        issuer: String,
        audience: String,
        deviceThumbprint: ByteArray,
        wallClockSeconds: Long,
        trustedServerTimeSeconds: Long,
        expectedKeyId: String = CommercialProductionAuthority.LICENSE_KEY_ID,
    ): CommercialVerifiedGrant? {
        if (!CommercialGrantToken.hasPinnedKeyId(token, expectedKeyId)) return null
        val result = nativeVerify(
            token,
            publicKeySEC1,
            issuer,
            audience,
            deviceThumbprint,
            wallClockSeconds,
            trustedServerTimeSeconds,
        )
        if (result.size != 7 || result[0] != 0L) return null
        val grant = when (result[1]) {
            1L -> CommercialRuntimeGrant.SUPPORTER
            2L -> CommercialRuntimeGrant.ALL_DEVICE
            else -> return null
        }
        return CommercialVerifiedGrant(
            grant = grant,
            offlineGrace = result[2] == 2L,
            issuedAtSeconds = result[3],
            expiresAtSeconds = result[4],
            graceUntilSeconds = result[5],
            version = result[6],
        )
    }

    private external fun nativeVerify(
        token: ByteArray,
        publicKeySEC1: ByteArray,
        issuer: String,
        audience: String,
        deviceThumbprint: ByteArray,
        wallClockSeconds: Long,
        trustedServerTimeSeconds: Long,
    ): LongArray
}
