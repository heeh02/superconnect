import Foundation

extension AppViewModel {
    /// Screen capture is the only unconditional source permission. Accessibility is required only
    /// when this intent allows immediate remote control, so view-only casting never gets trapped by
    /// an unrelated TCC grant.
    var hostReady: Bool {
        permissionIdentityDiagnostics.screenRecording == .granted
    }

    /// A non-authoritative observer result is not a denial and must not offer a grant flow. The
    /// user can only re-check until the current app obtains an authoritative preflight result.
    var permissionStateUnknown: Bool {
        permissionIdentityDiagnostics.hasUnknownPermissionState
    }

    /// Whether the current app may offer the normal System Settings request action. Temporary
    /// preview identities and unknown observers are informational states, not permission CTAs.
    var canRequestHostPermissions: Bool {
        guard permissionIdentityDiagnostics.permissionObservationAuthority == .authoritative,
              !permissionIdentityDiagnostics.hasTemporaryPreviewDenial else { return false }
        return permissionIdentityDiagnostics.screenRecording == .denied
            || (inputPolicy == .remoteControl
                && permissionIdentityDiagnostics.accessibility == .denied)
    }

    var requiredPermissionsReady: Bool {
        hostReady
            && (inputPolicy != .remoteControl
                || permissionIdentityDiagnostics.accessibility == .granted)
    }
}
