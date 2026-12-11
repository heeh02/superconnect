import Foundation

/// Already-observed host authorization facts. Reading this value is side-effect free: only the
/// explicit request/reset closures below may open System Settings or mutate TCC state.
struct HostPermissionSnapshot: Equatable {
    let screenRecording: Bool
    let accessibility: Bool
    let authority: PermissionObservationAuthority

    init(
        screenRecording: Bool,
        accessibility: Bool,
        authority: PermissionObservationAuthority = .authoritative
    ) {
        self.screenRecording = screenRecording
        self.accessibility = accessibility
        self.authority = authority
    }
}

/// Injectable boundary around the SystemPermissions operations used by AppViewModel. Keeping
/// status reads distinct from request/reset actions lets workspace navigation prove it never prompts.
struct HostPermissionDriver {
    let readStatus: () -> HostPermissionSnapshot
    let requestHost: (_ includeInput: Bool) -> Void
    let resetScreenRecording: () -> Void
    let resetAccessibility: () -> Void

    static let live = HostPermissionDriver(
        readStatus: {
            let status = SystemPermissions.hostStatus()
            return HostPermissionSnapshot(
                screenRecording: status.screenRecording,
                accessibility: status.accessibility,
                authority: .authoritative
            )
        },
        requestHost: { SystemPermissions.requestHost(includeInput: $0) },
        resetScreenRecording: { SystemPermissions.resetScreenRecording() },
        resetAccessibility: { SystemPermissions.resetAccessibility() }
    )
}

protocol PermissionPollingToken: AnyObject {
    func invalidate()
}

extension Timer: PermissionPollingToken {}

/// Small scheduling seam so idempotent polling can be tested without waiting or touching TCC.
struct PermissionPollingScheduler {
    let schedule: (@escaping () -> Void) -> any PermissionPollingToken

    static let live = PermissionPollingScheduler { tick in
        Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { _ in tick() }
    }
}
