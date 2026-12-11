package com.superconnect.receiver

private fun List<AdmissionAction>.requireKinds(vararg expected: AdmissionActionKind) {
    check(map { it.kind } == expected.toList()) { "admission actions mismatch: $this" }
}

fun main() {
    SessionAdmission(2).use { active ->
        val first = active.apply(AdmissionEvent(AdmissionEventKind.Accepted, 11)).single()
        val second = active.apply(AdmissionEvent(AdmissionEventKind.Accepted, 12)).single()
        check(first.kind == AdmissionActionKind.StartAuthTimer && first.timeoutMs == 10_000L)
        check(second.kind == AdmissionActionKind.StartAuthTimer && active.snapshot() ==
            AdmissionSnapshot(-1, 2, 2))
        val pairing = active.apply(AdmissionEvent(AdmissionEventKind.PairingPrompt, 12))
        pairing.requireKinds(AdmissionActionKind.CancelTimer, AdmissionActionKind.StartPairingTimer)
        check(pairing[0].token == second.token && pairing[1].timeoutMs == 75_000L)
        val pairingToken = pairing[1].token
        check(first.token != second.token && second.token != pairingToken)
        check(active.apply(AdmissionEvent(AdmissionEventKind.TimedOut, 12, second.token)).isEmpty())
        active.apply(AdmissionEvent(AdmissionEventKind.Authenticated, 11)).requireKinds(
            AdmissionActionKind.CancelTimer, AdmissionActionKind.Claim)
        active.apply(AdmissionEvent(AdmissionEventKind.Closed, 12)).requireKinds(
            AdmissionActionKind.CancelTimer, AdmissionActionKind.PendingReleased)
        check(active.activeId() == 11 &&
            active.apply(AdmissionEvent(AdmissionEventKind.Closed, 12)).isEmpty())
        active.apply(AdmissionEvent(AdmissionEventKind.Closed, 11)).requireKinds(
            AdmissionActionKind.ActiveReleased)
        check(active.snapshot() == AdmissionSnapshot(-1, 0, 2))
    }

    SessionAdmission(1).use { active ->
        val timer = active.apply(AdmissionEvent(AdmissionEventKind.Accepted, 21)).single()
        active.apply(AdmissionEvent(AdmissionEventKind.Accepted, 22)).requireKinds(
            AdmissionActionKind.RejectCapacity)
        active.apply(AdmissionEvent(AdmissionEventKind.TimedOut, 21, timer.token)).requireKinds(
            AdmissionActionKind.Close, AdmissionActionKind.PendingReleased)
        check(active.apply(AdmissionEvent(AdmissionEventKind.TimedOut, 21, timer.token)).isEmpty())
    }
    println("Android active Rust admission: capacity/claim/timeout/release passed")
}
