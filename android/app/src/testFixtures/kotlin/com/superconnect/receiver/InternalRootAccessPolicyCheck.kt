package com.superconnect.receiver

fun main() {
    fun expect(value: Boolean) { check(value) }

    expect(InternalRootAccessPolicy.controlEnabled(
        flag = true,
        debug = true,
        applicationId = InternalRootAccessPolicy.ROOT_APPLICATION_ID,
        flavor = InternalRootAccessPolicy.ROOT_FLAVOR,
    ))
    expect(!InternalRootAccessPolicy.controlEnabled(
        flag = false,
        debug = true,
        applicationId = InternalRootAccessPolicy.ROOT_APPLICATION_ID,
        flavor = InternalRootAccessPolicy.ROOT_FLAVOR,
    ))
    expect(!InternalRootAccessPolicy.controlEnabled(
        flag = true,
        debug = false,
        applicationId = InternalRootAccessPolicy.ROOT_APPLICATION_ID,
        flavor = InternalRootAccessPolicy.ROOT_FLAVOR,
    ))
    expect(!InternalRootAccessPolicy.controlEnabled(
        flag = true,
        debug = true,
        applicationId = "com.superconnect.receiver",
        flavor = InternalRootAccessPolicy.ROOT_FLAVOR,
    ))
    expect(!InternalRootAccessPolicy.controlEnabled(
        flag = true,
        debug = true,
        applicationId = InternalRootAccessPolicy.ROOT_APPLICATION_ID,
        flavor = "standard",
    ))
    expect(!InternalRootAccessPolicy.controlEnabled(
        flag = true,
        debug = true,
        applicationId = "com.superconnect.receiver.preview",
        flavor = InternalRootAccessPolicy.ROOT_FLAVOR,
    ))
    println("internal root access policy checks ok")
}
