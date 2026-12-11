package com.superconnect.receiver

private fun List<SessionReducerEffect>.one(type: Int): SessionReducerEffect =
    single().also { check(it.type == type) { "expected effect=$type, got=$this" } }

private fun opened(reducer: SessionReducer): Long {
    val start = reducer.apply(SessionReducerEvent(SessionReducer.EVENT_START))
    check(start.map { it.type } == listOf(SessionReducer.EFFECT_OPEN_TRANSPORT, SessionReducer.EFFECT_ARM_TIMER))
    reducer.apply(SessionReducerEvent(SessionReducer.EVENT_TRANSPORT_OPENED,
        operation = start.first().operation)).also { check(it.isEmpty()) }
    return start.last().timerToken
}

private fun trustedTrace() {
    SessionReducer("pad".toByteArray(), trustedLocal = true).use { reducer ->
        val timer = opened(reducer)
        var effect = reducer.apply(SessionReducerEvent(SessionReducer.EVENT_PEER_HELLO,
            identity = "mac".toByteArray())).one(SessionReducer.EFFECT_CLAIM_ADMISSION)
        effect = reducer.apply(SessionReducerEvent(SessionReducer.EVENT_ADMISSION_SUCCEEDED,
            operation = effect.operation, first = 91)).one(SessionReducer.EFFECT_SUBMIT_HELLO_ACK)
        effect = reducer.apply(SessionReducerEvent(SessionReducer.EVENT_FINAL_ACK_SUBMITTED,
            operation = effect.operation, flag = true)).one(SessionReducer.EFFECT_COMMIT_CAPABILITIES)
        val ready = reducer.apply(SessionReducerEvent(SessionReducer.EVENT_CAPABILITIES_COMMITTED,
            operation = effect.operation, flag = true))
        check(ready.map { it.type } == listOf(SessionReducer.EFFECT_CANCEL_TIMER,
            SessionReducer.EFFECT_NOTIFY_READY) && ready.first().timerToken == timer)
        check(reducer.apply(SessionReducerEvent(SessionReducer.EVENT_TRANSPORT_CLOSED,
            generation = reducer.generation + 1)).isEmpty())
        val terminal = reducer.apply(SessionReducerEvent(SessionReducer.EVENT_TRANSPORT_CLOSED))
        check(terminal.map { it.type } == listOf(SessionReducer.EFFECT_RELEASE_ADMISSION,
            SessionReducer.EFFECT_DISPOSE_RECORDS, SessionReducer.EFFECT_NOTIFY_CLOSED))
        check(reducer.apply(SessionReducerEvent(SessionReducer.EVENT_TRANSPORT_CLOSED)).isEmpty())
    }
}

private fun mutualTrace(enrollment: Boolean) {
    SessionReducer("pad".toByteArray(), trustedLocal = false).use { reducer ->
        opened(reducer)
        check(reducer.observeRecordVersion(1).isEmpty())
        var effect = reducer.apply(SessionReducerEvent(SessionReducer.EVENT_PEER_HELLO,
            first = if (enrollment) 80 else 0, authVersion = 1,
            identity = "mac".toByteArray())).one(SessionReducer.EFFECT_LOAD_CREDENTIAL)
        if (enrollment) {
            effect = reducer.apply(SessionReducerEvent(SessionReducer.EVENT_CREDENTIAL_LOADED,
                credentialState = SessionReducer.CREDENTIAL_MISSING,
                operation = effect.operation)).one(SessionReducer.EFFECT_REQUEST_ENROLLMENT)
            effect = reducer.apply(SessionReducerEvent(SessionReducer.EVENT_ENROLLMENT_APPROVED,
                operation = effect.operation, flag = true)).one(SessionReducer.EFFECT_PREPARE_ENROLLMENT)
            val prepared = reducer.apply(SessionReducerEvent(SessionReducer.EVENT_ENROLLMENT_PREPARED,
                operation = effect.operation, first = 70, second = 72, third = 91))
            check(prepared.map { it.type } == listOf(SessionReducer.EFFECT_SEND_HELLO_ACK,
                SessionReducer.EFFECT_SEND_ENROLLMENT))
        } else {
            effect = reducer.apply(SessionReducerEvent(SessionReducer.EVENT_CREDENTIAL_LOADED,
                credentialState = SessionReducer.CREDENTIAL_PRESENT, operation = effect.operation,
                first = 70)).one(SessionReducer.EFFECT_GENERATE_CHALLENGE)
            reducer.apply(SessionReducerEvent(SessionReducer.EVENT_CHALLENGE_GENERATED,
                operation = effect.operation, first = 72)).one(SessionReducer.EFFECT_SEND_HELLO_ACK)
        }
        effect = reducer.apply(SessionReducerEvent(SessionReducer.EVENT_PEER_AUTH,
            first = 73, second = 74)).one(SessionReducer.EFFECT_VERIFY_PEER_PROOF)
        effect = reducer.apply(SessionReducerEvent(SessionReducer.EVENT_PEER_PROOF_VERIFIED,
            operation = effect.operation, flag = true)).one(SessionReducer.EFFECT_CLAIM_ADMISSION)
        var effects = reducer.apply(SessionReducerEvent(SessionReducer.EVENT_ADMISSION_SUCCEEDED,
            operation = effect.operation, first = 90))
        if (enrollment) {
            effect = effects.one(SessionReducer.EFFECT_WRITE_CREDENTIAL)
            effect = reducer.apply(SessionReducerEvent(SessionReducer.EVENT_CREDENTIAL_WRITE_COMPLETED,
                operation = effect.operation, flag = true)).one(SessionReducer.EFFECT_CREATE_MUTUAL_PROOF)
        } else {
            effect = effects.one(SessionReducer.EFFECT_CREATE_MUTUAL_PROOF)
        }
        effect = reducer.apply(SessionReducerEvent(SessionReducer.EVENT_MUTUAL_PROOF_CREATED,
            operation = effect.operation, first = 75)).one(SessionReducer.EFFECT_SUBMIT_AUTH_ACK)
        effect = reducer.apply(SessionReducerEvent(SessionReducer.EVENT_FINAL_ACK_SUBMITTED,
            operation = effect.operation, flag = true)).one(
            SessionReducer.EFFECT_PREPARE_RECORD_CONTEXT)
        effect = reducer.recordMaterialPrepared(effect.operation,
            ByteArray(32) { 1 }, ByteArray(32) { 2 }, ByteArray(32) { 3 }).one(
            SessionReducer.EFFECT_ACTIVATE_RECORDS)
        effect = reducer.recordsActivated(effect.operation, true).one(
            SessionReducer.EFFECT_COMMIT_CAPABILITIES)
        effects = reducer.apply(SessionReducerEvent(SessionReducer.EVENT_CAPABILITIES_COMMITTED,
            operation = effect.operation, flag = true))
        check(effects.last().type == SessionReducer.EFFECT_NOTIFY_READY)
        check(reducer.apply(SessionReducerEvent(SessionReducer.EVENT_FINAL_ACK_SUBMITTED,
            operation = effect.operation, flag = true)).isEmpty())
    }
}

fun main() {
    trustedTrace()
    mutualTrace(enrollment = false)
    mutualTrace(enrollment = true)
    println("Android Rust session reducer: trusted/known/enrollment/stale/terminal traces passed")
}
