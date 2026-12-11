package com.superconnect.receiver

import java.nio.charset.StandardCharsets
import java.util.Base64

fun main() {
    val subject = "email_" + "A".repeat(43)
    val payload = "{" +
        "\"contract\":\"SC-EMAIL-ACTIVATION-v1\"," +
        "\"subject\":\"$subject\"," +
        "\"issuedAtUnixSeconds\":1000," +
        "\"expiresAtUnixSeconds\":1900," +
        "\"nonceBase64URL\":\"${encode(ByteArray(16) { 7 })}\"}"
    val token = "emailv1.${encode(payload.toByteArray(StandardCharsets.UTF_8))}.${encode(ByteArray(32) { 9 })}"
    val session = CommercialAccountSession(token, 1900)
    check(CommercialEmailSessionBinding.applicationUserName(session) == subject)
    check(CommercialEmailSessionBinding.applicationUserName(session.copy(expiresAtUnixSeconds = 1901)) == null)
    check(CommercialEmailSessionBinding.applicationUserName(
        CommercialAccountSession(token.replace("emailv1", "other-v1"), 1900),
    ) == null)
    val invalidPayload = payload.replace(subject, "person@example.com")
    val invalidToken = "emailv1.${encode(invalidPayload.toByteArray(StandardCharsets.UTF_8))}.${encode(ByteArray(32) { 9 })}"
    check(CommercialEmailSessionBinding.applicationUserName(CommercialAccountSession(invalidToken, 1900)) == null)
    println("android_email_session_binding_ok")
}

private fun encode(bytes: ByteArray): String =
    Base64.getUrlEncoder().withoutPadding().encodeToString(bytes)
