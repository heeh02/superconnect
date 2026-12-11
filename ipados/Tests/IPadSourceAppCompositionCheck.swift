import Foundation

private enum AppCompositionCheckError: Error {
    case failed(String)
}

private final class CaptureActionProbe {
    private(set) var started = false

    func request(grant: IPadCommercialRuntimeGrant?, userDidTap: Bool) {
        guard IPadSourceEntryPolicy.allowsCapture(
            grant: grant, userDidTapSourceEntry: userDidTap
        ) else { return }
        started = true
    }
}

@main
enum IPadSourceAppCompositionCheck {
    static func main() throws {
        try checkHiddenWithoutAllDeviceGrant()
        try checkExplicitAllDeviceAction()
        print("ipados_source_app_composition_ok")
    }

    private static func checkHiddenWithoutAllDeviceGrant() throws {
        for grant in [IPadCommercialRuntimeGrant?.none, .some(.supporter)] {
            let state = IPadSourceEntryPolicy.state(for: grant)
            try require(!state.visible && !state.enabled, "non-all-device entry was exposed")
            try require(
                !IPadSourceEntryPolicy.allowsCapture(
                    grant: grant, userDidTapSourceEntry: true
                ),
                "non-all-device action was accepted"
            )
        }
    }

    private static func checkExplicitAllDeviceAction() throws {
        let grant: IPadCommercialRuntimeGrant? = .some(.allDevice)
        let state = IPadSourceEntryPolicy.state(for: grant)
        try require(state.visible && state.enabled, "all-device entry was not enabled")
        let probe = CaptureActionProbe()
        probe.request(grant: grant, userDidTap: false)
        try require(!probe.started, "capture started without a user action")
        probe.request(grant: grant, userDidTap: true)
        try require(probe.started, "explicit all-device action did not start capture")
    }

    private static func require(_ value: Bool, _ message: String) throws {
        guard value else { throw AppCompositionCheckError.failed(message) }
    }
}
