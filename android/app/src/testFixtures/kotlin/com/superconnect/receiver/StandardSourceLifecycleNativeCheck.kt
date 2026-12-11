package com.superconnect.receiver

private sealed interface DriverCall {
    data class Started(val generation: ULong) : DriverCall
    data class Stopping(val generation: ULong) : DriverCall
    data class Stopped(val generation: ULong?) : DriverCall
}

private class RecordingSourceDriver : StandardSourceLifecyclePlatformDriver {
    val calls = mutableListOf<DriverCall>()
    override fun startDrivers(generation: ULong) { calls += DriverCall.Started(generation) }
    override fun stopDrivers(generation: ULong) { calls += DriverCall.Stopping(generation) }
    override fun stopped(generation: ULong?) { calls += DriverCall.Stopped(generation) }
}

private fun checkStartStopDrainAndCallbackFence() {
    val driver = RecordingSourceDriver()
    val runtime = StandardSourceLifecycleRuntime(driver, firstGeneration = 7u)
    check(runtime.start() == StandardSourceLifecycleEffect.StartDrivers(7u))
    check(driver.calls == listOf(DriverCall.Started(7u)))
    check(runtime.acceptsCallback(7u) && !runtime.acceptsCallback(6u))
    check(runtime.start() == StandardSourceLifecycleEffect.Rejected(
        StandardSourceLifecycleRejection.AlreadyRunning, 7u))
    check(driver.calls.size == 1)

    check(runtime.requestStop() == StandardSourceLifecycleEffect.StopDrivers(7u))
    check(!runtime.acceptsCallback(7u))
    check(runtime.requestStop() == null)
    check(runtime.driversDrained(6u) == null)
    check(runtime.snapshot().phase == StandardSourceLifecyclePhase.Stopping)
    check(driver.calls == listOf(DriverCall.Started(7u), DriverCall.Stopping(7u)))

    check(runtime.driversDrained(7u) == StandardSourceLifecycleEffect.Stopped(7u))
    check(runtime.driversDrained(7u) == null)
    check(driver.calls.last() == DriverCall.Stopped(7u))
    check(driver.calls.count { it is DriverCall.Stopped } == 1)
    check(runtime.start() == StandardSourceLifecycleEffect.StartDrivers(8u))
    check(!runtime.acceptsCallback(7u) && runtime.acceptsCallback(8u))

    check(runCatching { runtime.close() }.isFailure)
    check(runtime.acceptsCallback(8u))
    check(runtime.requestStop() == StandardSourceLifecycleEffect.StopDrivers(8u))
    check(runtime.driversDrained(8u) == StandardSourceLifecycleEffect.Stopped(8u))
    runtime.close()
    runtime.close()
    check(runCatching { runtime.snapshot() }.isFailure)
}

private fun checkGenerationExhaustionFailsClosed() {
    val driver = RecordingSourceDriver()
    val runtime = StandardSourceLifecycleRuntime(driver, firstGeneration = ULong.MAX_VALUE)
    check(runtime.start() == StandardSourceLifecycleEffect.StartDrivers(ULong.MAX_VALUE))
    check(runtime.requestStop() == StandardSourceLifecycleEffect.StopDrivers(ULong.MAX_VALUE))
    check(runtime.driversDrained(ULong.MAX_VALUE) ==
        StandardSourceLifecycleEffect.Stopped(ULong.MAX_VALUE))
    check(runtime.start() == StandardSourceLifecycleEffect.Rejected(
        StandardSourceLifecycleRejection.GenerationExhausted, null))
    check(driver.calls.count { it is DriverCall.Started } == 1)
    check(runtime.snapshot() == StandardSourceLifecycleSnapshot(
        StandardSourceLifecyclePhase.Stopped, null, ULong.MAX_VALUE))
    runtime.close()
}

private fun checkIdleStopIsExplicitlyStopped() {
    val driver = RecordingSourceDriver()
    val runtime = StandardSourceLifecycleRuntime(driver)
    check(runtime.requestStop() == StandardSourceLifecycleEffect.Stopped(null))
    check(driver.calls == listOf(DriverCall.Stopped(null)))
    check(runtime.requestStop() == null)
    runtime.close()
}

private fun checkNativeFreeFailureRetainsExactHandleForRetry() {
    val driver = RecordingSourceDriver()
    var frees = 0
    val runtime = StandardSourceLifecycleRuntime(driver, freeHandle = { handle ->
        frees += 1
        if (frees == 1) error("synthetic native free failure")
        StandardSourceLifecycleNative.nativeFree(handle)
    })
    runtime.start(); runtime.requestStop(); runtime.driversDrained(1u)
    check(runCatching { runtime.close() }.isFailure)
    check(runtime.snapshot().phase == StandardSourceLifecyclePhase.Stopped) {
        "failed native free discarded its still-owned lifecycle handle"
    }
    runtime.close()
    check(frees == 2 && runCatching { runtime.snapshot() }.isFailure)
}

fun main() {
    check(StandardSourceLifecycleNative.nativeAbiVersion() == 1)
    checkStartStopDrainAndCallbackFence()
    checkGenerationExhaustionFailsClosed()
    checkIdleStopIsExplicitlyStopped()
    checkNativeFreeFailureRetainsExactHandleForRetry()
    println("ok: Android STANDARD source lifecycle JNI runtime enforces generation and drain fencing")
}
