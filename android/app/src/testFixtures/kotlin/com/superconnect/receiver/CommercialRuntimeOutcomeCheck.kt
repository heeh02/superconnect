package com.superconnect.receiver

private fun terminalOutcome(
    state: String,
    status: String,
    reason: String,
): String = """
{
  "contract":"COMMERCIAL-SDK-C-OUTCOME-v1",
  "runtimeSessionId":"rts_android_direct_1",
  "sessionVersion":1,
  "state":"$state",
  "access":{
    "applicationId":"superconnect",
    "clientTargetId":"superconnect.android.direct",
    "status":"$status",
    "capabilities":[],
    "issuedAt":2000000001,
    "validUntil":null,
    "offlineUntil":null,
    "entitlementVersion":0,
    "policyRevision":0,
    "safeReasonCode":"$reason",
    "deviceId":null,
    "licenseEnvelope":null
  },
  "nextAction":{"type":"complete"}
}
""".trimIndent()

fun main() {
    val signedOut = checkNotNull(CommercialRuntimeOutcome.parse(
        terminalOutcome("locked", "locked", "signed_out"),
    ))
    check(CommercialRuntimePolicy.isSignedOutCompletion(
        CommercialRuntimeAbi.COMMAND_SIGN_OUT,
        signedOut.access.status,
        signedOut.state,
        signedOut.access.safeReasonCode,
        signedOut.nextAction is CommercialRuntimeNextAction.Complete,
    ))
    check(!CommercialRuntimePolicy.isAccountDeletedCompletion(
        CommercialRuntimeAbi.COMMAND_MANAGE_ACCOUNT,
        signedOut.access.status,
        signedOut.state,
        signedOut.access.safeReasonCode,
        signedOut.nextAction is CommercialRuntimeNextAction.Complete,
    ))

    val deleted = checkNotNull(CommercialRuntimeOutcome.parse(
        terminalOutcome("revoked", "revoked", "account_deleted"),
    ))
    check(CommercialRuntimePolicy.isAccountDeletedCompletion(
        CommercialRuntimeAbi.COMMAND_MANAGE_ACCOUNT,
        deleted.access.status,
        deleted.state,
        deleted.access.safeReasonCode,
        deleted.nextAction is CommercialRuntimeNextAction.Complete,
    ))
    check(!CommercialRuntimePolicy.isSignedOutCompletion(
        CommercialRuntimeAbi.COMMAND_SIGN_OUT,
        deleted.access.status,
        deleted.state,
        deleted.access.safeReasonCode,
        deleted.nextAction is CommercialRuntimeNextAction.Complete,
    ))

    check(CommercialRuntimeOutcome.parse(
        terminalOutcome("locked", "locked", "signed_out")
            .replace("\"nextAction\":{\"type\":\"complete\"}",
                "\"nextAction\":{\"type\":\"wait\"}"),
    )?.nextAction is CommercialRuntimeNextAction.Wait)
    // Active SDK 1.3 outcomes need the local SDK's verified v2 projection before grant mapping.
    check(CommercialRuntimeOutcome.parse(
        terminalOutcome("active", "active", "none"),
    ) == null)
    println("android commercial Runtime 1.3 terminal outcome checks ok")
}
