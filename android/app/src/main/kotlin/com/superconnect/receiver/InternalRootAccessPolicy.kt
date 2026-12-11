package com.superconnect.receiver

/**
 * Maintainer-only test access. Every input is checked so a release or wrong package can never turn
 * this development composition into a commercial or silently unlocked Standard build.
 */
internal object InternalRootAccessPolicy {
    const val ROOT_APPLICATION_ID = "com.superconnect.receiver.root"
    const val ROOT_FLAVOR = "root"

    fun enabled(
        flag: Boolean,
        debug: Boolean,
        applicationId: String,
        flavor: String,
    ): Boolean = flag && debug && applicationId == ROOT_APPLICATION_ID && flavor == ROOT_FLAVOR

    fun sourceEnabled(access: Boolean, sourceFlag: Boolean): Boolean = access && sourceFlag

    fun controlEnabled(access: Boolean, controlFlag: Boolean): Boolean = access && controlFlag
}
