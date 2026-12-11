package com.superconnect.receiver

/** Thin JNI surface for the provider-neutral Commercial Runtime SDK. */
internal object CommercialRuntimeNative {
    init { System.loadLibrary("superconnect_wire") }

    @JvmStatic external fun nativeAbiVersion(): Int
    @JvmStatic external fun nativeCreate(config: ByteArray): Long
    @JvmStatic external fun nativePerform(handle: Long, command: Int): ByteArray
    @JvmStatic external fun nativeVerifyCachedLicenseV2(
        handle: Long,
        token: ByteArray,
        wallClockUnixSeconds: Long,
        lastTrustedServerUnixSeconds: Long,
    ): ByteArray
    @JvmStatic external fun nativeAcceptRuntimeResume(
        handle: Long,
        runtimeSessionId: String,
        sessionVersion: Long,
    ): Int
    @JvmStatic external fun nativeAcceptDeviceProof(
        handle: Long,
        challengeId: String,
        publicKeySEC1Base64Url: String,
        signatureDERBase64Url: String,
    ): Int
    @JvmStatic external fun nativeBuildDeviceProofMessage(
        payloadBase64Url: String,
        expectedAudience: String,
        publicKeySEC1: ByteArray,
    ): ByteArray?
    @JvmStatic external fun nativeDestroy(handle: Long)

    fun createOrNull(config: ByteArray): Long? = runCatching {
        check(nativeAbiVersion() == CommercialRuntimeAbi.VERSION) {
            "commercial runtime SDK ABI mismatch"
        }
        nativeCreate(config).takeIf { it != 0L }
    }.getOrNull()

    fun perform(handle: Long, command: Int): CommercialRuntimeAbi.PerformResult? {
        if (handle == 0L) return null
        val response = runCatching { nativePerform(handle, command) }.getOrNull() ?: return null
        return CommercialRuntimeAbi.decodePerformResponse(response)
    }

    fun verifyCachedLicenseV2(
        handle: Long,
        token: ByteArray,
        wallClockUnixSeconds: Long,
        lastTrustedServerUnixSeconds: Long,
    ): CommercialRuntimeAbi.PerformResult? {
        if (handle == 0L || token.isEmpty() || token.size > 4_096 ||
            wallClockUnixSeconds <= 0L || lastTrustedServerUnixSeconds <= 0L) {
            return null
        }
        val response = runCatching {
            nativeVerifyCachedLicenseV2(
                handle, token, wallClockUnixSeconds, lastTrustedServerUnixSeconds,
            )
        }.getOrNull() ?: return null
        return CommercialRuntimeAbi.decodePerformResponse(response)
    }

    fun canonicalDeviceProofMessage(payloadBase64Url: String, publicKeySEC1: ByteArray): ByteArray? =
        runCatching {
            nativeBuildDeviceProofMessage(
                payloadBase64Url,
                CommercialRuntimeV2Authority.ANDROID_AUDIENCE,
                publicKeySEC1,
            )
        }.getOrNull()
}
