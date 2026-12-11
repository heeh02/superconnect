/// NWPathMonitor already coalesces unchanged paths. Do not derive a generation from interface names:
/// two different Wi-Fi networks commonly both report `satisfied + en0:wifi`.
struct WirelessPathGenerationTracker {
    private var hasBaseline = false

    mutating func observePathDelivery() -> Bool {
        if !hasBaseline {
            hasBaseline = true
            return false
        }
        return true
    }

    mutating func reset() { hasBaseline = false }
}
