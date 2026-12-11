package com.superconnect.receiver

private class FakeStandardSourceReceiverDiscoveryDriver : StandardSourceReceiverDiscoveryDriver {
    var starts = 0
    var stops = 0
    var closes = 0
    var callbacks: StandardSourceReceiverDiscoveryDriver.Callbacks? = null
    private val historicalCallbacks = mutableListOf<StandardSourceReceiverDiscoveryDriver.Callbacks>()

    override fun start(callbacks: StandardSourceReceiverDiscoveryDriver.Callbacks) {
        starts += 1
        this.callbacks = callbacks
        historicalCallbacks += callbacks
    }

    override fun stop() {
        stops += 1
        callbacks = null
    }

    override fun close() {
        closes += 1
        stop()
    }

    fun resolve(endpoint: StandardSourceDiscoveredEndpoint) {
        callbacks?.resolved(endpoint)
    }

    fun resolveFromRetiredBrowse(index: Int, endpoint: StandardSourceDiscoveredEndpoint) {
        historicalCallbacks[index].resolved(endpoint)
    }

    fun retiredBrowseCount(): Int = historicalCallbacks.size

    fun lose(serviceName: String) {
        callbacks?.serviceLost(serviceName)
    }

    fun fail(detail: String) {
        callbacks?.failed(detail)
    }
}

private fun requireDiscoveryTarget(
    snapshot: StandardSourceReceiverDiscoverySnapshot,
    host: String,
    port: Int,
): StandardSourceTarget = checkNotNull(snapshot.targets.singleOrNull {
    it.host == host && it.port == port
}) { "expected one target for $host:$port, got ${snapshot.targets}" }

private fun discoveryOwnerHonorsAuthorizationAndWorkspaceGates() {
    val driver = FakeStandardSourceReceiverDiscoveryDriver()
    val snapshots = mutableListOf<StandardSourceReceiverDiscoverySnapshot>()
    val owner = StandardSourceReceiverDiscoveryOwner(driver, snapshots::add)

    owner.start()
    check(driver.starts == 0) { "discovery started before authorization and Source workspace" }
    owner.setAuthorized(true)
    check(driver.starts == 0) { "discovery started while Receiver workspace was active" }
    owner.setSourceWorkspaceActive(true)
    check(driver.starts == 1) { "Source workspace did not start NSD browse" }
    check(owner.snapshot().browsing)

    driver.resolve(StandardSourceDiscoveredEndpoint("Mac Receiver", "192.168.1.10", 8888))
    driver.resolve(StandardSourceDiscoveredEndpoint("mac receiver.", "192.168.1.10.", 8888))
    check(owner.snapshot().targets.size == 1) {
        "case/trailing-dot duplicate created a second target"
    }
    check(requireDiscoveryTarget(owner.snapshot(), "192.168.1.10", 8888).id.startsWith("nsd:"))

    driver.resolve(StandardSourceDiscoveredEndpoint("Mac Receiver", "192.168.1.10", 8890))
    check(owner.snapshot().targets.size == 1) {
        "one service endpoint update retained a stale host/port target"
    }
    check(requireDiscoveryTarget(owner.snapshot(), "192.168.1.10", 8890).port == 8890)

    val manual = StandardSourceTarget("manual:192.168.1.10:8890", "Manual", "192.168.1.10", 8890)
    check(mergeStandardSourceTargets(owner.snapshot().targets, manual).size == 1) {
        "manual and discovered aliases for one endpoint were not merged"
    }
    val differentManual = StandardSourceTarget("manual:10.0.0.2:8888", "Manual 2", "10.0.0.2", 8888)
    check(mergeStandardSourceTargets(owner.snapshot().targets, differentManual).size == 2)

    driver.lose("MAC RECEIVER")
    check(owner.snapshot().targets.isEmpty()) { "service loss retained a stale endpoint" }

    owner.setSourceWorkspaceActive(false)
    check(driver.stops >= 1) { "leaving Source workspace did not stop NSD browse" }
    check(!owner.snapshot().browsing && owner.snapshot().targets.isEmpty())
    owner.setSourceWorkspaceActive(true)
    check(driver.starts == 2) { "Source workspace re-entry did not restart NSD browse" }
    check(snapshots.any { it.browsing })
    owner.setAuthorized(false)
    check(!owner.snapshot().browsing && owner.snapshot().targets.isEmpty()) {
        "authorization revocation left discovery active"
    }
    check(driver.stops >= 2) { "authorization revocation did not stop NSD browse" }
    owner.close()
    check(driver.closes == 1)
}

private fun discoveryOwnerRejectsRetiredCallbacks() {
    val driver = FakeStandardSourceReceiverDiscoveryDriver()
    val owner = StandardSourceReceiverDiscoveryOwner(driver)
    owner.start()
    owner.setAuthorized(true)
    owner.setSourceWorkspaceActive(true)
    check(driver.starts == 1)
    owner.setSourceWorkspaceActive(false)
    owner.setSourceWorkspaceActive(true)
    check(driver.starts == 2)
    check(driver.retiredBrowseCount() == 2)
    driver.resolveFromRetiredBrowse(
        0,
        StandardSourceDiscoveredEndpoint("retired", "192.168.1.99", 8888),
    )
    check(owner.snapshot().targets.isEmpty()) {
        "retired NSD callback repopulated a stopped browse generation"
    }
    driver.resolve(StandardSourceDiscoveredEndpoint("current", "192.168.1.11", 8888))
    check(owner.snapshot().targets.size == 1)
    owner.close()
}

private fun discoveryOwnerSurfacesBrowseFailureWithoutCreatingATarget() {
    val driver = FakeStandardSourceReceiverDiscoveryDriver()
    val owner = StandardSourceReceiverDiscoveryOwner(driver)
    owner.start()
    owner.setAuthorized(true)
    owner.setSourceWorkspaceActive(true)
    driver.fail("NSD unavailable")
    val failed = owner.snapshot()
    check(!failed.browsing && failed.targets.isEmpty())
    check(failed.failure == "NSD unavailable")
    check(driver.stops >= 1) { "browse failure did not stop the platform driver" }
    owner.close()
}

private fun standardSourceTargetMergeDoesNotChangeConnectionState() {
    val profile = ProductPolicy.sourceWorkspaceProfileV2
    val idle = StandardSourceWorkspaceState.initial(profile).select(StandardWorkspace.Source)
    val discovered = StandardSourceTarget("nsd:mac|192.168.1.10|8888", "Mac Receiver", "192.168.1.10", 8888)
    val projected = idle.copy(
        discovery = StandardTargetDiscoveryState.Settled,
        targets = mergeStandardSourceTargets(listOf(discovered), null),
        selectedTarget = discovered,
    )
    check(projected.connection == StandardSourceConnectionState.Idle) {
        "discovery projection fabricated a connection state"
    }
    check(!projected.canRequestProjection) {
        "discovery projection enabled MediaProjection before control Ready"
    }
}

fun main() {
    discoveryOwnerHonorsAuthorizationAndWorkspaceGates()
    discoveryOwnerRejectsRetiredCallbacks()
    discoveryOwnerSurfacesBrowseFailureWithoutCreatingATarget()
    standardSourceTargetMergeDoesNotChangeConnectionState()
    println("ok: Standard Android source NSD owner gates, deduplicates, stops, and stays connection-neutral")
}
