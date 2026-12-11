package com.superconnect.receiver

fun main() {
    fun expect(value: Boolean) { check(value) }

    expect(InternalRootAccessPolicy.enabled(
        flag = true,
        debug = true,
        applicationId = InternalRootAccessPolicy.ROOT_APPLICATION_ID,
        flavor = InternalRootAccessPolicy.ROOT_FLAVOR,
    ))
    expect(!InternalRootAccessPolicy.enabled(
        flag = false,
        debug = true,
        applicationId = InternalRootAccessPolicy.ROOT_APPLICATION_ID,
        flavor = InternalRootAccessPolicy.ROOT_FLAVOR,
    ))
    expect(!InternalRootAccessPolicy.enabled(
        flag = true,
        debug = false,
        applicationId = InternalRootAccessPolicy.ROOT_APPLICATION_ID,
        flavor = InternalRootAccessPolicy.ROOT_FLAVOR,
    ))
    expect(!InternalRootAccessPolicy.enabled(
        flag = true,
        debug = true,
        applicationId = "com.superconnect.receiver",
        flavor = InternalRootAccessPolicy.ROOT_FLAVOR,
    ))
    expect(!InternalRootAccessPolicy.enabled(
        flag = true,
        debug = true,
        applicationId = InternalRootAccessPolicy.ROOT_APPLICATION_ID,
        flavor = "standard",
    ))
    expect(InternalRootAccessPolicy.sourceEnabled(access = true, sourceFlag = true))
    expect(!InternalRootAccessPolicy.sourceEnabled(access = false, sourceFlag = true))
    expect(!InternalRootAccessPolicy.sourceEnabled(access = true, sourceFlag = false))
    expect(InternalRootAccessPolicy.controlEnabled(access = true, controlFlag = true))
    expect(!InternalRootAccessPolicy.controlEnabled(access = false, controlFlag = true))
    expect(!InternalRootAccessPolicy.controlEnabled(access = true, controlFlag = false))
    println("internal root access policy checks ok")
}
