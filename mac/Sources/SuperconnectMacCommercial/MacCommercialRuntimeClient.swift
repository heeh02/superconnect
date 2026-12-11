import AppKit
import Foundation
import SuperconnectBaselineEntitlement

#if SC_COMMERCIAL_RUNTIME_SDK
import SuperconnectCommercialRuntimeFFI
#endif

public enum MacCommercialRuntimeIntent: Equatable, Sendable {
    case ensureAccess
    case restoreAccess
    case manageAccount
    case signOut

    public var commandCode: UInt32 {
        switch self {
        case .ensureAccess: return 1
        case .manageAccount: return 2
        case .restoreAccess: return 3
        case .signOut: return 4
        }
    }

    public static func foregroundIntent(after current: Self?) -> Self {
        current ?? .ensureAccess
    }
}

@MainActor
public protocol MacCommercialRuntimeAccessing: AnyObject {
    var canRequestRuntimeIntent: Bool { get }
    func requestRuntimeIntent(_ intent: MacCommercialRuntimeIntent)
}

enum MacCommercialRuntimeCommand: Equatable, Sendable {
    case ensureAccess
    case manageAccount
    case restoreAccess
    case signOut

    init(_ intent: MacCommercialRuntimeIntent) {
        switch intent {
        case .ensureAccess: self = .ensureAccess
        case .manageAccount: self = .manageAccount
        case .restoreAccess: self = .restoreAccess
        case .signOut: self = .signOut
        }
    }

    var rawValue: UInt32 { intent.commandCode }

    var intent: MacCommercialRuntimeIntent {
        switch self {
        case .ensureAccess: return .ensureAccess
        case .manageAccount: return .manageAccount
        case .restoreAccess: return .restoreAccess
        case .signOut: return .signOut
        }
    }
}

struct MacCommercialRuntimeHostedFlowGate {
    private var opened = Set<String>()

    mutating func openIfNeeded(
        sessionID: String,
        url: URL,
        force: Bool = false,
        opener: () -> Bool
    ) -> Bool {
        let key = "\(sessionID)|\(url.absoluteString)"
        guard (force || !opened.contains(key)), opener() else { return false }
        opened.insert(key)
        return true
    }
}

/// Main-actor composition owner for the provider-neutral SDK. Network calls and C ABI calls run on
/// one serial worker. The app only receives typed outcomes and verified grants on the main actor.
@MainActor
public final class MacCommercialRuntimeClient: MacCommercialRuntimeAccessing {
    public typealias HostedFlowOpener = @MainActor (URL) -> Bool
    public typealias AccessUpdate = @MainActor (VerifiedCommercialGrant?) -> Void

    public let configuration: MacCommercialRuntimeConfiguration
    public var onAccessUpdate: AccessUpdate?

    private let grantRuntime: MacCommercialAccessRuntime
    private let installationID: String?
    private let opener: HostedFlowOpener
    private let now: @MainActor () -> Date
    private let queue = DispatchQueue(label: "com.superconnect.commercial.runtime", qos: .userInitiated)
    private var worker: (any MacCommercialRuntimeWorking)?
    private var inFlight = false
    private var stopped = false
    private var hostedFlowGate = MacCommercialRuntimeHostedFlowGate()
    private var currentCommand: MacCommercialRuntimeCommand?

    public var canRequestRuntimeIntent: Bool { !stopped && !inFlight }

    public init(
        configuration: MacCommercialRuntimeConfiguration,
        grantRuntime: MacCommercialAccessRuntime,
        opener: @escaping HostedFlowOpener = { NSWorkspace.shared.open($0) }
    ) throws {
        self.configuration = configuration
        self.grantRuntime = grantRuntime
        self.opener = opener
        self.now = Date.init
        #if SC_COMMERCIAL_RUNTIME_SDK
        guard configuration.supportsExplicitAccountDeletion,
              grantRuntime.audience == MacCommercialRuntimeConfiguration.expectedLicenseAudience,
              grantRuntime.acceptsRuntimeEnvironment(configuration.environment) else {
            throw MacCommercialRuntimeError.invalidConfiguration
        }
        let keyStore = MacCommercialDeviceKeyStore()
        let identity = try keyStore.loadOrCreate()
        let installationID = try MacCommercialRuntimeInstallationStore().loadOrCreate(for: identity)
        self.installationID = installationID
        let configJSON = try configuration.sdkJSON(
            installationID: installationID,
            publicKeyThumbprint: identity.thumbprintSHA256.scBase64URL
        )
        self.worker = try MacCommercialRuntimeNativeWorker(
            configuration: configJSON,
            keyStore: keyStore,
            identity: identity,
            expectedAudience: grantRuntime.audience
        )
        #else
        self.installationID = nil
        throw MacCommercialRuntimeError.sdkUnavailable
        #endif
    }

    init(
        configuration: MacCommercialRuntimeConfiguration,
        grantRuntime: MacCommercialAccessRuntime,
        installationID: String,
        worker: any MacCommercialRuntimeWorking,
        opener: @escaping HostedFlowOpener,
        now: @escaping @MainActor () -> Date = Date.init
    ) {
        self.configuration = configuration
        self.grantRuntime = grantRuntime
        self.installationID = installationID
        self.worker = worker
        self.opener = opener
        self.now = now
    }

    public func applicationDidBecomeActive() {
        let foregroundIntent = MacCommercialRuntimeIntent.foregroundIntent(
            after: currentCommand?.intent
        )
        schedule(
            command: MacCommercialRuntimeCommand(foregroundIntent),
            explicit: false
        )
    }

    /// Reprojects secure cached access. SDK 1.3 always routes the token through the additive v2 C
    /// verifier; it never falls back to the local SC-LICENSE-v1 parser.
    public func restoreCachedAccess() {
        guard !stopped, !inFlight else { return }
        if configuration.supportsDirectionLicenseV2 {
            scheduleSDKCachedRestore()
            return
        }
        let grant = restoreCachedGrantIfValid()
        onAccessUpdate?(grant)
    }

    public func requestRuntimeIntent(_ intent: MacCommercialRuntimeIntent) {
        schedule(command: MacCommercialRuntimeCommand(intent), explicit: true)
    }

    public func shutdown() {
        stopped = true
        inFlight = false
        currentCommand = nil
        worker = nil
        onAccessUpdate = nil
    }

    private func schedule(command: MacCommercialRuntimeCommand, explicit: Bool) {
        guard !stopped, !inFlight else { return }
        guard let worker else { return }
        let reset = currentCommand != nil && currentCommand != command
        currentCommand = command
        inFlight = true
        queue.async { [weak self, worker] in
            do {
                if reset { try worker.restart() }
                let outcome = try worker.advance(command: command)
                Task { @MainActor [weak self] in
                    self?.handle(outcome: outcome, explicit: explicit)
                }
            } catch {
                Task { @MainActor [weak self] in
                    self?.handle(error: error)
                }
            }
        }
    }

    private func handle(outcome: MacCommercialRuntimeOutcome, explicit: Bool) {
        guard !stopped else { return }
        inFlight = false
        let completedIntent = currentCommand?.intent
        if case .complete = outcome.nextAction,
           outcome.isExplicitAccountDeletionCompletion(
               command: completedIntent,
               sdkVersion: configuration.sdkVersion
           ) {
            do {
                try grantRuntime.completeExplicitAccountDeletion()
                currentCommand = nil
            } catch {
                // Keep ManageAccount selected. The SDK terminal cursor is already complete, so the
                // next foreground observation starts a fresh idempotent management session and can
                // retry the local fence/cache tail without resurrecting access.
                currentCommand = completedIntent.map(MacCommercialRuntimeCommand.init)
            }
            onAccessUpdate?(nil)
            return
        }
        if case .complete = outcome.nextAction {
            currentCommand = nil
        }
        switch outcome.nextAction {
        case let .openHostedURL(url, expiresAt):
            guard expiresAt > Self.nowUnixSeconds(), configuration.trusts(url) else {
                lock(for: outcome, command: completedIntent)
                onAccessUpdate?(nil)
                return
            }
            if configuration.supportsDirectionLicenseV2 {
                let hasVerifiedCache =
                    grantRuntime.provider.current.effectiveDirectionCapabilities != nil
                if !explicit, hasVerifiedCache {
                    return
                }
                _ = hostedFlowGate.openIfNeeded(
                    sessionID: outcome.runtimeSessionID,
                    url: url,
                    force: explicit,
                    opener: { self.opener(url) }
                )
                if hasVerifiedCache { return }
                scheduleSDKCachedRestore()
                return
            }
            let cachedGrant = restoreCachedGrantIfValid()
            if !explicit, let cachedGrant {
                onAccessUpdate?(cachedGrant)
                return
            }
            _ = hostedFlowGate.openIfNeeded(
                sessionID: outcome.runtimeSessionID,
                url: url,
                force: explicit,
                opener: { self.opener(url) }
            )
            if explicit {
                if let cachedGrant {
                    onAccessUpdate?(cachedGrant)
                    return
                }
            }
            lock(for: outcome, command: completedIntent)
            onAccessUpdate?(nil)
        case .signDeviceChallenge:
            // The worker consumes all sign actions before returning. Seeing one here means the
            // bounded native loop rejected the response shape.
            lock(for: outcome, command: completedIntent)
            onAccessUpdate?(nil)
        case .wait, .upgradeSDK:
            if configuration.supportsDirectionLicenseV2 {
                scheduleSDKCachedRestore()
                return
            }
            if let cachedGrant = restoreCachedGrantIfValid() {
                onAccessUpdate?(cachedGrant)
                return
            }
            lock(for: outcome, command: completedIntent)
            onAccessUpdate?(nil)
        case .complete:
            if accepts(outcome: outcome) {
                guard let token = outcome.access.licenseEnvelope?.data(using: .utf8) else {
                    lock(for: outcome, command: completedIntent)
                    onAccessUpdate?(nil)
                    return
                }
                do {
                    let serverTime = Date(
                        timeIntervalSince1970: TimeInterval(outcome.access.issuedAt)
                    )
                    let grant: VerifiedCommercialGrant
                    if configuration.supportsDirectionLicenseV2,
                       let verified = outcome.verifiedLicenseV2 {
                        grant = try grantRuntime.acceptSDKVerifiedDirectionGrant(
                            token: token,
                            verified: verified,
                            authenticatedServerTime: serverTime
                        )
                    } else {
                        grant = try grantRuntime.acceptAuthenticatedServerGrant(
                            token: token,
                            authenticatedServerTime: serverTime
                        )
                    }
                    onAccessUpdate?(grant)
                } catch {
                    if configuration.supportsDirectionLicenseV2 {
                        invalidateV2CachedAccess()
                    } else {
                        lock(for: outcome, command: completedIntent)
                    }
                    onAccessUpdate?(nil)
                }
            } else {
                if configuration.supportsDirectionLicenseV2 {
                    invalidateV2CachedAccess()
                } else {
                    lock(for: outcome, command: completedIntent)
                }
                onAccessUpdate?(nil)
            }
        }
    }

    private func handle(error: Error) {
        guard !stopped else { return }
        inFlight = false
        #if SC_COMMERCIAL_RUNTIME_SDK
        if case let MacCommercialRuntimeError.sdkStatus(status) = error,
           status == Int32(SC_COMMERCIAL_TRANSPORT_UNAVAILABLE),
           configuration.supportsDirectionLicenseV2 {
            scheduleSDKCachedRestore()
            return
        }
        if case let MacCommercialRuntimeError.sdkStatus(status) = error,
           status == Int32(SC_COMMERCIAL_TRANSPORT_UNAVAILABLE),
           let cachedGrant = restoreCachedGrantIfValid() {
            // Keep a locally verified, still-valid grant projected during a transient runtime
            // transport outage. The next foreground event retries the same SDK cursor.
            onAccessUpdate?(cachedGrant)
            return
        }
        if case let MacCommercialRuntimeError.sdkStatus(status) = error,
           status == Int32(SC_COMMERCIAL_TRANSPORT_REJECTED) {
            _ = try? grantRuntime.lockAndRemoveLocalGrant()
        }
        if case let MacCommercialRuntimeError.sdkStatus(status) = error,
           status == Int32(SC_COMMERCIAL_PROTOCOL_ERROR),
           configuration.supportsDirectionLicenseV2 {
            invalidateV2CachedAccess()
        }
        #endif
        grantRuntime.provider.lock()
        onAccessUpdate?(nil)
    }

    private func lock(
        for outcome: MacCommercialRuntimeOutcome,
        command: MacCommercialRuntimeIntent?
    ) {
        if outcome.state == .revoked
            || outcome.access.status == "revoked"
            || outcome.access.safeReasonCode == "access_revoked"
            || outcome.access.safeReasonCode == "signed_out" {
            do {
                let cleanup = try grantRuntime.lockAndRemoveLocalGrant()
                if cleanup.needsRetry {
                    currentCommand = command.map(MacCommercialRuntimeCommand.init)
                }
            } catch {
                currentCommand = command.map(MacCommercialRuntimeCommand.init)
            }
        } else {
            grantRuntime.provider.lock()
        }
    }

    private func accepts(outcome: MacCommercialRuntimeOutcome) -> Bool {
        outcome.isAuthorized(
            for: installationID ?? "",
            configuration: configuration
        )
    }

    private func restoreCachedGrantIfValid() -> VerifiedCommercialGrant? {
        try? grantRuntime.restoreCachedGrant(now: now())
    }

    private func scheduleSDKCachedRestore() {
        guard !stopped, !inFlight, let worker else { return }
        let record: MacCommercialCachedGrant
        do {
            record = try grantRuntime.cachedGrantForSDKVerification()
        } catch {
            grantRuntime.provider.lock()
            onAccessUpdate?(nil)
            return
        }
        let wallClock = Self.unixSeconds(now())
        inFlight = true
        queue.async { [weak self, worker] in
            do {
                let verified = try worker.verifyCachedLicenseV2(
                    token: record.token,
                    wallClockUnixSeconds: wallClock,
                    lastTrustedServerUnixSeconds: record.lastTrustedServerUnixSeconds
                )
                Task { @MainActor [weak self] in
                    guard let self, !self.stopped else { return }
                    self.inFlight = false
                    do {
                        let grant = try self.grantRuntime.acceptSDKReverifiedCachedDirectionGrant(
                            record: record,
                            verified: verified
                        )
                        self.onAccessUpdate?(grant)
                    } catch {
                        self.grantRuntime.provider.lock()
                        self.onAccessUpdate?(nil)
                    }
                }
            } catch {
                Task { @MainActor [weak self] in
                    guard let self, !self.stopped else { return }
                    self.inFlight = false
                    self.invalidateV2CachedAccess()
                    self.onAccessUpdate?(nil)
                }
            }
        }
    }

    private static func nowUnixSeconds() -> UInt64 {
        unixSeconds(Date())
    }

    private static func unixSeconds(_ date: Date) -> UInt64 {
        UInt64(max(0, date.timeIntervalSince1970.rounded(.down)))
    }

    private func invalidateV2CachedAccess() {
        _ = try? grantRuntime.lockAndRemoveLocalGrant()
        grantRuntime.provider.lock()
    }
}
