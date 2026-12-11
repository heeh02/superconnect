import Foundation
import AppKit
import SuperconnectCore
import SuperconnectProducer

enum AppSigningMode: String, Equatable {
    case adHoc = "ad-hoc"
    case localSelfSigned = "local-self-signed"
    case appleTeam = "apple-team"
    case unknown

    init(metadataValue: Any?) {
        self = (metadataValue as? String).flatMap(Self.init(rawValue:)) ?? .unknown
    }
}

/// Value-only interpretation of Apple's permission preflight results for the current app identity.
/// `.temporaryPreviewIdentity` does not claim a grant or denial for another bundle: it only explains
/// why an ad-hoc preview cannot reuse the authorization belonging to the installed signed app.
enum PermissionIdentityState: Equatable {
    case granted
    case denied
    case unknown
    case temporaryPreviewIdentity

    var isGranted: Bool { self == .granted }
}

enum PermissionObservationAuthority: Equatable {
    case authoritative
    case unknown
}

struct PermissionIdentityDiagnostics: Equatable {
    let signingMode: AppSigningMode
    let screenRecording: PermissionIdentityState
    let accessibility: PermissionIdentityState
    let installedApplicationPath: String
    let permissionObservationAuthority: PermissionObservationAuthority

    var isTemporaryPreview: Bool { signingMode == .adHoc }

    var hasTemporaryPreviewDenial: Bool {
        screenRecording == .temporaryPreviewIdentity
            || accessibility == .temporaryPreviewIdentity
    }

    var hasUnknownPermissionState: Bool {
        screenRecording == .unknown || accessibility == .unknown
    }

    var identityUnverified: Bool { signingMode == .unknown }
}

enum HostPermissionRequest: Equatable {
    case screenRecording
    case accessibility
    case none
}

/// Permission gates, keyed by role so the future receiver can declare different (or no)
/// requirements. A source always needs Screen Recording; Accessibility is intent-scoped and is
/// required only when the receiving device may immediately control this Mac. Returns the `AppError`
/// to surface as `.needsPermission`, or nil when all required gates are satisfied.
enum SystemPermissions {
    /// Pure diagnostic seam: consumes only already-observed values plus signed Info.plist metadata.
    /// It never opens System Settings, requests/reset permissions, or reads the TCC database.
    static func identityDiagnostics(
        screenRecording: Bool,
        accessibility: Bool,
        infoDictionary: [String: Any]? = Bundle.main.infoDictionary,
        applicationPath: String? = nil,
        permissionObservationAuthority: PermissionObservationAuthority = .authoritative
    ) -> PermissionIdentityDiagnostics {
        let signingMode = AppSigningMode(
            metadataValue: infoDictionary?["SuperconnectSigningMode"]
        )
        let installedApplicationPath: String
        if let applicationPath, !applicationPath.isEmpty {
            installedApplicationPath = applicationPath
        } else if infoDictionary?["CFBundleIdentifier"] as? String == "com.superconnect.root" {
            installedApplicationPath = "/Applications/superconnect_root.app"
        } else {
            installedApplicationPath = "/Applications/Superconnect.app"
        }

        func state(for granted: Bool) -> PermissionIdentityState {
            // A non-authoritative observation must never be upgraded to granted merely because
            // the transport returned a stale/default Boolean.
            if permissionObservationAuthority == .unknown { return .unknown }
            if granted { return .granted }
            switch signingMode {
            case .adHoc: return .temporaryPreviewIdentity
            case .unknown, .localSelfSigned, .appleTeam: return .denied
            }
        }

        return PermissionIdentityDiagnostics(
            signingMode: signingMode,
            screenRecording: state(for: screenRecording),
            accessibility: state(for: accessibility),
            installedApplicationPath: installedApplicationPath,
            permissionObservationAuthority: permissionObservationAuthority
        )
    }

    static func preflight(for role: Role, intent: ProjectionIntent) -> AppError? {
        switch role {
        case .host:
            if !ScreenCapture.hasScreenRecordingPermission() {
                ScreenCapture.requestScreenRecordingPermission()
                return .needsScreenRecording
            }
            if requiresAccessibility(for: role, intent: intent)
                && !InputInjector.hasAccessibilityPermission() {
                InputInjector.requestAccessibilityPermission()
                return .needsAccessibility
            }
            return nil
        case .receiver:
            // A future receiver only displays a stream — no capture/inject gates today.
            return nil
        }
    }

    static func requiresAccessibility(for role: Role, intent: ProjectionIntent) -> Bool {
        role == .host && intent.inputPolicy == .remoteControl
    }

    /// Read-only status (no prompts / no side effects) for the GUI's permissions section.
    static func hostStatus() -> (screenRecording: Bool, accessibility: Bool) {
        (ScreenCapture.hasScreenRecordingPermission(), InputInjector.hasAccessibilityPermission())
    }

    /// Trigger the grant flow (opens System Settings panes) for whatever host gates are missing.
    static func requestHost(includeInput: Bool) {
        let screenRecording = ScreenCapture.hasScreenRecordingPermission()
        let accessibility = InputInjector.hasAccessibilityPermission()
        switch nextHostRequest(
            screenRecording: screenRecording,
            accessibility: accessibility,
            includeInput: includeInput
        ) {
        case .screenRecording:
            if !ScreenCapture.requestScreenRecordingPermission() {
                openScreenRecordingSettings()
            }
        case .accessibility:
            InputInjector.requestAccessibilityPermission()
        case .none:
            break
        }
    }

    /// The mandatory capture grant always comes first. Requesting Accessibility in the same user
    /// action makes System Settings navigate away from Screen Recording before the user can grant it.
    static func nextHostRequest(
        screenRecording: Bool,
        accessibility: Bool,
        includeInput: Bool
    ) -> HostPermissionRequest {
        if !screenRecording { return .screenRecording }
        if includeInput && !accessibility { return .accessibility }
        return .none
    }

    /// Reset THIS app's Screen Recording grant and re-prompt. This is intentionally separate from
    /// `requestHost`: a normal permission request must never silently revoke an existing grant. It exists
    /// for stale TCC records where System Settings shows Superconnect as enabled but CoreGraphics still
    /// denies the currently installed signed binary.
    static func resetScreenRecording() {
        resetOwnTCCService("ScreenCapture") {
            ScreenCapture.requestScreenRecordingPermission()
        }
    }

    /// Reset THIS app's Accessibility (input-injection) grant and re-prompt. For the rare stale-TCC case
    /// where the toggle shows authorized but `CGEventPost` is inert.
    static func resetAccessibility() {
        resetOwnTCCService("Accessibility") {
            InputInjector.requestAccessibilityPermission()
        }
    }

    /// The Standard app isn't sandboxed, so it may spawn `tccutil`; resetting its OWN bundle id needs no
    /// extra privilege. Re-prompts afterward so macOS evaluates the current binary and the user can grant
    /// the service again. Callers must expose this only as an explicit user action.
    private static func resetOwnTCCService(_ service: String, reRequest: () -> Void) {
        let bid = Bundle.main.bundleIdentifier ?? "com.superconnect.mac"
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
        p.arguments = ["reset", service, bid]
        try? p.run()
        p.waitUntilExit()
        reRequest()
    }

    /// `CGRequestScreenCaptureAccess` may decline without inserting the app into the list on current
    /// macOS betas. Always land on the exact pane so the user can use Add and select the canonical app.
    private static func openScreenRecordingSettings() {
        guard let url = URL(
            string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"
        ) else { return }
        NSWorkspace.shared.open(url)
    }
}
