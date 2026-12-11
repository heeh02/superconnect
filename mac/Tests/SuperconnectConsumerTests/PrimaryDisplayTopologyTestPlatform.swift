import CoreGraphics
@testable import SuperconnectPrivateMirrorPrimary

final class FakePrimaryDisplayPlatform: PrimaryDisplayPlatform {
    enum Call: Equatable {
        case begin(Int)
        case configure(Int, CGDirectDisplayID, CGPoint)
        case complete(Int, PrimaryDisplayConfigurationScope)
        case cancel(Int)
    }

    typealias Configuration = Int
    var mainDisplay: CGDirectDisplayID = 1
    var active: [CGDirectDisplayID] = []
    var online: [CGDirectDisplayID] = []
    var identities: [CGDirectDisplayID: String] = [:]
    var mirrored: Set<CGDirectDisplayID> = []
    var bounds: [CGDirectDisplayID: CGRect] = [:]
    var failBeginCalls: Set<Int> = []
    var failConfigureCalls: Set<Int> = []
    var failCompleteCalls: Set<Int> = []
    var mutateOnFailedCompleteCalls: Set<Int> = []
    var corruptAfterCompleteCalls: Set<Int> = []
    var mutateBoundsAfterReadCalls: Set<Int> = []
    var mainAfterRead: [Int: CGDirectDisplayID] = [:]
    var mutateIdentityAfterReadCalls: Set<Int> = []
    private var nextConfiguration = 1
    private var configureCalls = 0
    private var boundsReads = 0
    private var mainReads = 0
    private var identityReads = 0
    private(set) var completeCalls = 0
    private(set) var calls: [Call] = []
    private var pending: [Int: [CGDirectDisplayID: CGPoint]] = [:]

    func currentMainDisplay() -> CGDirectDisplayID {
        mainReads += 1
        let result = mainDisplay
        if let next = mainAfterRead[mainReads] { mainDisplay = next }
        return result
    }
    func activeDisplays() -> [CGDirectDisplayID]? { active }
    func onlineDisplays() -> [CGDirectDisplayID]? { online }
    func stableIdentity(_ display: CGDirectDisplayID) -> String? {
        identityReads += 1
        let result = identities[display]
        if mutateIdentityAfterReadCalls.contains(identityReads) {
            identities[display] = "replacement-\(display)"
        }
        return result
    }
    func isDisplayMirrored(_ display: CGDirectDisplayID) -> Bool { mirrored.contains(display) }
    func displayBounds(_ display: CGDirectDisplayID) -> CGRect {
        boundsReads += 1
        let result = bounds[display] ?? .zero
        if mutateBoundsAfterReadCalls.contains(boundsReads), var frame = bounds[99] {
            frame.origin.x += 1
            bounds[99] = frame
        }
        return result
    }

    func beginConfiguration() -> Int? {
        let configuration = nextConfiguration
        nextConfiguration += 1
        calls.append(.begin(configuration))
        guard !failBeginCalls.contains(configuration) else { return nil }
        pending[configuration] = [:]
        return configuration
    }

    func configureOrigin(
        _ configuration: Int,
        display: CGDirectDisplayID,
        origin: CGPoint
    ) -> Bool {
        configureCalls += 1
        calls.append(.configure(configuration, display, origin))
        guard !failConfigureCalls.contains(configureCalls) else { return false }
        pending[configuration, default: [:]][display] = origin
        return true
    }

    func completeConfiguration(
        _ configuration: Int,
        scope: PrimaryDisplayConfigurationScope
    ) -> Bool {
        completeCalls += 1
        calls.append(.complete(configuration, scope))
        let shouldFail = failCompleteCalls.contains(completeCalls)
        if !shouldFail || mutateOnFailedCompleteCalls.contains(completeCalls) {
            apply(configuration)
        } else {
            pending[configuration] = nil
        }
        if corruptAfterCompleteCalls.contains(completeCalls), var frame = bounds[99] {
            frame.origin.x += 1
            bounds[99] = frame
        }
        return !shouldFail
    }

    func cancelConfiguration(_ configuration: Int) {
        calls.append(.cancel(configuration))
        pending[configuration] = nil
    }

    private func apply(_ configuration: Int) {
        for (display, origin) in pending.removeValue(forKey: configuration) ?? [:] {
            guard var frame = bounds[display] else { continue }
            frame.origin = origin
            bounds[display] = frame
        }
        if let nextMain = active.first(where: { bounds[$0]?.origin == .zero }) {
            mainDisplay = nextMain
        }
    }
}
