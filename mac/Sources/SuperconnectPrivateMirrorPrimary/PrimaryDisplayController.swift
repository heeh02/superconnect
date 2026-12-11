import ColorSync
import CoreGraphics
import Foundation
import SuperconnectProducer

/// Stable failure stages for the paid display-topology transaction. CoreGraphics error codes stay
/// private; product/UI layers consume only the typed result and never infer that a mutation worked.
public enum PrimaryDisplayTopologyError: Error, Equatable, Sendable {
    case snapshotUnavailable
    case targetUnavailable
    case mirroredTopologyUnsupported
    case invalidDisplayGeometry
    case beginPromotion
    case configurePromotion
    case completePromotion
    case promotionPostcondition
    case beginRestoration
    case restorationTopologyChanged
    case configureRestoration
    case completeRestoration
    case restorationPostcondition
}

public enum PrimaryDisplayTopologyState: Equatable, Sendable {
    case inactive
    case active(displayID: CGDirectDisplayID)
    case busy(activeDisplayID: CGDirectDisplayID)
    case promotionFailed(error: PrimaryDisplayTopologyError)
    case restorationFailed(displayID: CGDirectDisplayID, error: PrimaryDisplayTopologyError)
}

enum PrimaryDisplayConfigurationScope: Equatable { case application }

/// A deliberately small CoreGraphics seam. Tests inject an in-memory topology; only the production
/// adapter below calls display configuration APIs.
protocol PrimaryDisplayPlatform: AnyObject {
    associatedtype Configuration

    func currentMainDisplay() -> CGDirectDisplayID
    func activeDisplays() -> [CGDirectDisplayID]?
    func onlineDisplays() -> [CGDirectDisplayID]?
    func stableIdentity(_ display: CGDirectDisplayID) -> String?
    func isDisplayMirrored(_ display: CGDirectDisplayID) -> Bool
    func displayBounds(_ display: CGDirectDisplayID) -> CGRect
    func beginConfiguration() -> Configuration?
    func configureOrigin(
        _ configuration: Configuration,
        display: CGDirectDisplayID,
        origin: CGPoint
    ) -> Bool
    func completeConfiguration(
        _ configuration: Configuration,
        scope: PrimaryDisplayConfigurationScope
    ) -> Bool
    func cancelConfiguration(_ configuration: Configuration)
}

private final class CoreGraphicsPrimaryDisplayPlatform: PrimaryDisplayPlatform {
    func currentMainDisplay() -> CGDirectDisplayID { CGMainDisplayID() }
    func activeDisplays() -> [CGDirectDisplayID]? { Self.displayList(CGGetActiveDisplayList) }
    func onlineDisplays() -> [CGDirectDisplayID]? { Self.displayList(CGGetOnlineDisplayList) }
    func stableIdentity(_ display: CGDirectDisplayID) -> String? {
        guard let unmanaged = CGDisplayCreateUUIDFromDisplayID(display) else { return nil }
        let uuid = unmanaged.takeRetainedValue()
        guard let value = CFUUIDCreateString(nil, uuid) else { return nil }
        return "\(value)|\(CGDisplayVendorNumber(display))|\(CGDisplayModelNumber(display))|"
            + "\(CGDisplaySerialNumber(display))|\(CGDisplayUnitNumber(display))"
    }
    func isDisplayMirrored(_ display: CGDirectDisplayID) -> Bool {
        CGDisplayIsInMirrorSet(display) != 0
    }
    func displayBounds(_ display: CGDirectDisplayID) -> CGRect { CGDisplayBounds(display) }

    func beginConfiguration() -> CGDisplayConfigRef? {
        var configuration: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&configuration) == .success else { return nil }
        return configuration
    }

    func configureOrigin(
        _ configuration: CGDisplayConfigRef,
        display: CGDirectDisplayID,
        origin: CGPoint
    ) -> Bool {
        guard let x = Self.coordinate(origin.x), let y = Self.coordinate(origin.y) else {
            return false
        }
        return CGConfigureDisplayOrigin(configuration, display, x, y) == .success
    }

    func completeConfiguration(
        _ configuration: CGDisplayConfigRef,
        scope: PrimaryDisplayConfigurationScope
    ) -> Bool {
        switch scope {
        case .application:
            return CGCompleteDisplayConfiguration(configuration, .forAppOnly) == .success
        }
    }

    func cancelConfiguration(_ configuration: CGDisplayConfigRef) {
        CGCancelDisplayConfiguration(configuration)
    }

    private static func displayList(
        _ getter: (UInt32, UnsafeMutablePointer<CGDirectDisplayID>?, UnsafeMutablePointer<UInt32>?) -> CGError
    ) -> [CGDirectDisplayID]? {
        var expected: UInt32 = 0
        guard getter(0, nil, &expected) == .success, expected > 0 else { return nil }
        var displays = [CGDirectDisplayID](repeating: 0, count: Int(expected))
        var actual = expected
        guard getter(expected, &displays, &actual) == .success,
              actual == expected else { return nil }
        return Array(displays.prefix(Int(actual)))
    }

    private static func coordinate(_ value: CGFloat) -> Int32? {
        guard value.isFinite, value.rounded(.towardZero) == value,
              value >= CGFloat(Int32.min), value <= CGFloat(Int32.max) else { return nil }
        return Int32(value)
    }
}

private struct DisplayFrame: Equatable, Sendable {
    let id: CGDirectDisplayID
    let stableIdentity: String
    let bounds: CGRect
}

private struct DisplayIdentity: Equatable, Sendable {
    let id: CGDirectDisplayID
    let stableIdentity: String
}

private struct DisplayTopologySnapshot: Equatable, Sendable {
    let mainDisplay: CGDirectDisplayID
    let activeFrames: [DisplayFrame]
    let onlineDisplays: [DisplayIdentity]

    var activeIDs: [CGDirectDisplayID] { activeFrames.map(\.id) }
    var onlineIDs: [CGDirectDisplayID] { onlineDisplays.map(\.id) }

    func translated(toMakeMain target: CGDirectDisplayID) -> DisplayTopologySnapshot? {
        guard let targetFrame = activeFrames.first(where: { $0.id == target }) else { return nil }
        let offset = targetFrame.bounds.origin
        let frames = activeFrames.map { frame in
            DisplayFrame(
                id: frame.id,
                stableIdentity: frame.stableIdentity,
                bounds: CGRect(
                    origin: CGPoint(
                        x: frame.bounds.origin.x - offset.x,
                        y: frame.bounds.origin.y - offset.y
                    ),
                    size: frame.bounds.size
                )
            )
        }
        return DisplayTopologySnapshot(
            mainDisplay: target,
            activeFrames: frames,
            onlineDisplays: onlineDisplays
        )
    }
}

public enum PrimaryDisplayPromotionOutcome {
    case active(PrimaryDisplayController.RestoreToken)
    case failed(PrimaryDisplayTopologyError)
    /// A configuration was consumed and exact rollback could not be proven. The token is authority
    /// for a later retry and must never be discarded merely because promotion itself failed.
    case restorationRequired(
        PrimaryDisplayController.RestoreToken,
        PrimaryDisplayTopologyError
    )
}

public enum PrimaryDisplayRestorationOutcome {
    case restored
    /// The configuration was not proven restored. The returned token is the only authority for a
    /// later explicit retry. It never adopts an unrelated post-commit topology as new overwrite
    /// authority; only the original and the exact topology requested by this transaction are valid.
    case retryRequired(
        PrimaryDisplayController.RestoreToken,
        PrimaryDisplayTopologyError
    )
}

/// Performs one atomic paid topology mutation and creates the complete token required to undo it.
public enum PrimaryDisplayController {
    public struct RestoreToken: Equatable, Sendable {
        fileprivate let original: DisplayTopologySnapshot
        /// The exact topology committed by this owner. A normal later restore may only overwrite
        /// this state (or observe that somebody already restored `original`). This prevents a user
        /// or another app's same-display rearrangement from being silently discarded.
        fileprivate let expectedCurrent: DisplayTopologySnapshot?
        let promotedDisplay: CGDirectDisplayID
        fileprivate let wasAlreadyMain: Bool

        fileprivate init(
            original: DisplayTopologySnapshot,
            expectedCurrent: DisplayTopologySnapshot?,
            promotedDisplay: CGDirectDisplayID,
            wasAlreadyMain: Bool
        ) {
            self.original = original
            self.expectedCurrent = expectedCurrent
            self.promotedDisplay = promotedDisplay
            self.wasAlreadyMain = wasAlreadyMain
        }

        fileprivate func retaining(expectedCurrent: DisplayTopologySnapshot?) -> Self {
            Self(
                original: original,
                expectedCurrent: expectedCurrent,
                promotedDisplay: promotedDisplay,
                wasAlreadyMain: wasAlreadyMain
            )
        }
    }

    public static func promote(_ display: VirtualDisplay) -> PrimaryDisplayPromotionOutcome {
        promote(displayID: display.displayID, using: CoreGraphicsPrimaryDisplayPlatform())
    }

    public static func restore(
        _ token: RestoreToken
    ) -> PrimaryDisplayRestorationOutcome {
        restore(token, using: CoreGraphicsPrimaryDisplayPlatform())
    }

    static func promote<Platform: PrimaryDisplayPlatform>(
        displayID: CGDirectDisplayID,
        using platform: Platform
    ) -> PrimaryDisplayPromotionOutcome {
        let original: DisplayTopologySnapshot
        switch snapshot(using: platform) {
        case .success(let value): original = value
        case .failure(let error): return .failed(error)
        }
        guard original.activeIDs.contains(displayID) else { return .failed(.targetUnavailable) }
        let token = RestoreToken(
            original: original,
            expectedCurrent: original,
            promotedDisplay: displayID,
            wasAlreadyMain: original.mainDisplay == displayID
        )
        guard !token.wasAlreadyMain else { return .active(token) }
        guard let requested = original.translated(toMakeMain: displayID) else {
            return .failed(.targetUnavailable)
        }
        let transactionToken = token.retaining(expectedCurrent: requested)
        guard let configuration = platform.beginConfiguration() else {
            return .failed(.beginPromotion)
        }
        for frame in requested.activeFrames {
            guard platform.configureOrigin(
                configuration,
                display: frame.id,
                origin: frame.bounds.origin
            ) else {
                platform.cancelConfiguration(configuration)
                return .failed(.configurePromotion)
            }
        }
        // Complete consumes the configuration even when it reports failure. In either failure case
        // below the platform may already have mutated, so exact rollback is mandatory.
        guard platform.completeConfiguration(configuration, scope: .application) else {
            return rollbackAfterFailedPromotion(
                transactionToken, cause: .completePromotion, using: platform
            )
        }
        guard case .success(let observed) = snapshot(using: platform), observed == requested else {
            return rollbackAfterFailedPromotion(
                transactionToken, cause: .promotionPostcondition, using: platform
            )
        }
        return .active(transactionToken)
    }

    static func restore<Platform: PrimaryDisplayPlatform>(
        _ token: RestoreToken,
        using platform: Platform
    ) -> PrimaryDisplayRestorationOutcome {
        guard !token.wasAlreadyMain else { return .restored }
        let current: DisplayTopologySnapshot
        switch snapshot(using: platform) {
        case .success(let observed): current = observed
        case .failure:
            return .retryRequired(token, .restorationTopologyChanged)
        }
        if current == token.original { return .restored }
        guard let expected = token.expectedCurrent, current == expected else {
            return .retryRequired(token, .restorationTopologyChanged)
        }
        return performRestoration(token, using: platform)
    }

    private static func performRestoration<Platform: PrimaryDisplayPlatform>(
        _ token: RestoreToken,
        using platform: Platform
    ) -> PrimaryDisplayRestorationOutcome {
        guard let configuration = platform.beginConfiguration() else {
            return .retryRequired(token, .beginRestoration)
        }
        for frame in token.original.activeFrames {
            guard platform.configureOrigin(
                configuration,
                display: frame.id,
                origin: frame.bounds.origin
            ) else {
                platform.cancelConfiguration(configuration)
                return .retryRequired(token, .configureRestoration)
            }
        }
        guard platform.completeConfiguration(configuration, scope: .application) else {
            return assessConsumedRestoration(
                token, error: .completeRestoration, using: platform
            )
        }
        guard case .success(let observed) = snapshot(using: platform),
              observed == token.original else {
            return assessConsumedRestoration(
                token, error: .restorationPostcondition, using: platform
            )
        }
        return .restored
    }

    private static func assessConsumedRestoration<Platform: PrimaryDisplayPlatform>(
        _ token: RestoreToken,
        error: PrimaryDisplayTopologyError,
        using platform: Platform
    ) -> PrimaryDisplayRestorationOutcome {
        guard case .success(let current) = snapshot(using: platform) else {
            return .retryRequired(token, error)
        }
        if current == token.original { return .restored }
        // CoreGraphics commits a configuration as one transaction. Only the pre-transaction state
        // and requested final state belong to this owner. Any third topology may be a concurrent
        // user/app rearrangement and must never be adopted as fresh overwrite authority.
        guard current == token.expectedCurrent else {
            return .retryRequired(token, .restorationTopologyChanged)
        }
        return .retryRequired(token, error)
    }

    private static func rollbackAfterFailedPromotion<Platform: PrimaryDisplayPlatform>(
        _ token: RestoreToken,
        cause: PrimaryDisplayTopologyError,
        using platform: Platform
    ) -> PrimaryDisplayPromotionOutcome {
        // This runs synchronously immediately after our own consumed/incorrect commit. Unlike a
        // later user-triggered restore it may repair the exact topology this transaction requested.
        // If readback is neither that exact topology nor the original, retain the existing token and
        // fail closed; an unknown layout may belong to the user or another process.
        switch emergencyRestore(token, using: platform) {
        case .restored:
            return .failed(cause)
        case .retryRequired(let retained, let restoreError):
            return .restorationRequired(retained, restoreError)
        }
    }

    private static func emergencyRestore<Platform: PrimaryDisplayPlatform>(
        _ token: RestoreToken,
        using platform: Platform
    ) -> PrimaryDisplayRestorationOutcome {
        let current: DisplayTopologySnapshot
        switch snapshot(using: platform) {
        case .success(let observed): current = observed
        case .failure: return .retryRequired(token, .restorationTopologyChanged)
        }
        if current == token.original { return .restored }
        guard current == token.expectedCurrent else {
            return .retryRequired(token, .restorationTopologyChanged)
        }
        return performRestoration(token, using: platform)
    }

    private static func snapshot<Platform: PrimaryDisplayPlatform>(
        using platform: Platform
    ) -> Result<DisplayTopologySnapshot, PrimaryDisplayTopologyError> {
        let first: DisplayTopologySnapshot
        switch sample(using: platform) {
        case .success(let value): first = value
        case .failure(let error): return .failure(error)
        }
        let second: DisplayTopologySnapshot
        switch sample(using: platform) {
        case .success(let value): second = value
        case .failure(let error): return .failure(error)
        }
        guard first == second else { return .failure(.snapshotUnavailable) }
        return .success(second)
    }

    /// One complete topology sample. `snapshot` always requires two identical consecutive samples,
    /// covering main-display, identities, mirror state and every frame rather than merely IDs.
    private static func sample<Platform: PrimaryDisplayPlatform>(
        using platform: Platform
    ) -> Result<DisplayTopologySnapshot, PrimaryDisplayTopologyError> {
        let main = platform.currentMainDisplay()
        guard let active = canonicalIDs(platform.activeDisplays()),
              let onlineIDs = canonicalIDs(platform.onlineDisplays()),
              !active.isEmpty,
              Set(active).isSubset(of: Set(onlineIDs)),
              active.contains(main) else {
            return .failure(.snapshotUnavailable)
        }
        guard !onlineIDs.contains(where: platform.isDisplayMirrored) else {
            return .failure(.mirroredTopologyUnsupported)
        }
        var identities: [CGDirectDisplayID: String] = [:]
        var online: [DisplayIdentity] = []
        for id in onlineIDs {
            guard let identity = platform.stableIdentity(id), !identity.isEmpty else {
                return .failure(.snapshotUnavailable)
            }
            identities[id] = identity
            online.append(DisplayIdentity(id: id, stableIdentity: identity))
        }
        guard Set(identities.values).count == identities.count else {
            return .failure(.snapshotUnavailable)
        }
        var frames: [DisplayFrame] = []
        for id in active {
            let bounds = platform.displayBounds(id)
            guard valid(bounds), let identity = identities[id] else {
                return .failure(.invalidDisplayGeometry)
            }
            frames.append(DisplayFrame(id: id, stableIdentity: identity, bounds: bounds))
        }
        return .success(DisplayTopologySnapshot(
            mainDisplay: main,
            activeFrames: frames,
            onlineDisplays: online
        ))
    }

    private static func canonicalIDs(_ ids: [CGDirectDisplayID]?) -> [CGDirectDisplayID]? {
        guard let ids, !ids.contains(0), Set(ids).count == ids.count else { return nil }
        return ids.sorted()
    }

    private static func valid(_ bounds: CGRect) -> Bool {
        [bounds.origin.x, bounds.origin.y, bounds.width, bounds.height].allSatisfy {
            $0.isFinite && $0.rounded(.towardZero) == $0
                && $0 >= CGFloat(Int32.min) && $0 <= CGFloat(Int32.max)
        } && bounds.width > 0 && bounds.height > 0
    }
}
