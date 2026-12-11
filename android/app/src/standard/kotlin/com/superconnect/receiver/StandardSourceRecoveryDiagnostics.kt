package com.superconnect.receiver

/** Stable, non-sensitive cause even after a failed session is detached and wiped. */
internal fun standardSourceRecoveryFailureCategory(
    session: StandardSourceSessionSnapshot?,
    recovery: StandardSourceConnectionFailure?,
    terminal: StandardSourceConnectionTerminal?,
    detail: String?,
): String {
    terminal?.let { reason -> return when (reason) {
        StandardSourceConnectionTerminal.AuthenticationRejected -> "authentication"
        StandardSourceConnectionTerminal.ProtocolIncompatible -> "protocol"
        StandardSourceConnectionTerminal.UserCancelled -> "user_cancelled"
        StandardSourceConnectionTerminal.RecoveryWindowExpired -> "recovery_window_expired"
        StandardSourceConnectionTerminal.IdentifierSpaceExhausted -> "identifier_space_exhausted"
    } }
    session?.failureClass?.let { failure -> return when (failure) {
        StandardSourceSessionFailure.Network -> "network"
        StandardSourceSessionFailure.Timeout -> "timeout"
        StandardSourceSessionFailure.AuthenticationRejected -> "authentication"
        StandardSourceSessionFailure.ProtocolIncompatible -> "protocol"
        StandardSourceSessionFailure.UserCancelled -> "user_cancelled"
    } }
    recovery?.let { failure -> return when (failure) {
        StandardSourceConnectionFailure.NetworkDown,
        StandardSourceConnectionFailure.NetworkUnreachable -> "network"
        StandardSourceConnectionFailure.PathLost -> "path_lost"
        StandardSourceConnectionFailure.AddressChanged -> "address_changed"
        StandardSourceConnectionFailure.Timeout -> "timeout"
        StandardSourceConnectionFailure.AuthenticationRejected -> "authentication"
        StandardSourceConnectionFailure.ProtocolIncompatible -> "protocol"
        StandardSourceConnectionFailure.UserCancelled -> "user_cancelled"
    } }
    return when {
        detail?.contains("drain", ignoreCase = true) == true -> "drain"
        detail?.contains("route", ignoreCase = true) == true -> "route"
        else -> "none"
    }
}
