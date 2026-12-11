package com.superconnect.receiver

/**
 * Host-only stand-in for the AGP-generated standardDebug BuildConfig.
 *
 * The plain kotlinc Source gate does not run AGP, so it has no generated Java BuildConfig. Keep
 * these values aligned with defaultConfig + the `standard` flavor in app/build.gradle.kts. Root
 * values are intentionally not substituted: this gate exercises the maintained Standard graph.
 */
internal object BuildConfig {
    const val DEBUG = true
    const val APPLICATION_ID = "com.superconnect.receiver"
    const val FLAVOR = "standard"
    const val SC_INTERNAL_ROOT_ACCESS = false
    const val SC_INTERNAL_ROOT_SOURCE_ACCESS = false
    const val SC_INTERNAL_ROOT_CONTROL_ACCESS = false
}
