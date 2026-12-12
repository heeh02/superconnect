package com.superconnect.receiver

/** Only the isolated debug identity can enable the experimental system gesture service. */
internal object InternalRootAccessPolicy {
    const val ROOT_APPLICATION_ID = "com.superconnect.receiver.root"
    const val ROOT_FLAVOR = "root"

    fun controlEnabled(
        flag: Boolean,
        debug: Boolean,
        applicationId: String,
        flavor: String,
    ): Boolean = flag && debug && applicationId == ROOT_APPLICATION_ID && flavor == ROOT_FLAVOR
}
