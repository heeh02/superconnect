import Foundation
import ServiceManagement

/// Convenience facade over macOS Login Items (SMAppService, macOS 13+). Registers the enclosing
/// `.app` bundle to launch at login so a headless Mac mini boots → app starts → (with auto-connect)
/// the tablet becomes the screen. `.mainApp` registers the running bundle by its current path; it
/// survives a self-signed/ad-hoc signature and does NOT require `/Applications` (that constraint is
/// for `.daemon`/`.loginItem(identifier:)` helper plists, which we deliberately don't use).
///
/// Leaf module: it knows nothing about devices, connections, or entitlements — toggling it cannot
/// affect any other subsystem (the project's decoupling rule). Pure system facade.
enum LoginItemService {
    /// True only when macOS has the login item ACTIVELY enabled (not merely registered-pending-approval).
    static var isEnabled: Bool { SMAppService.mainApp.status == .enabled }

    /// True when the user previously disabled the item in System Settings and must re-approve it there.
    static var needsApproval: Bool { SMAppService.mainApp.status == .requiresApproval }

    /// The user's effective INTENT: enabled OR registered-pending-approval both mean "they want it on"
    /// (only the OS approval is outstanding). The toggle initializes from this so it never shows OFF next
    /// to the orange "needs approval" hint, and reconciles to it after a (un)register attempt.
    static var intendedOn: Bool {
        let s = SMAppService.mainApp.status
        return s == .enabled || s == .requiresApproval
    }

    /// Register / unregister the app as a login item. Never throws into the caller; logs failures to the
    /// shared diag file. Returns true on success. Idempotent (no-op if already in the target state).
    @discardableResult
    static func setEnabled(_ on: Bool) -> Bool {
        do {
            if on {
                guard SMAppService.mainApp.status != .enabled else { return true }
                try SMAppService.mainApp.register()
            } else {
                guard SMAppService.mainApp.status != .notRegistered else { return true }
                try SMAppService.mainApp.unregister()
            }
            diag("set \(on) → status=\(SMAppService.mainApp.status.rawValue)")
            return true
        } catch {
            // `.requiresApproval` surfaces as a thrown error on some macOS builds — it is the expected
            // "user must confirm in System Settings" case, not a hard failure. The UI reads needsApproval.
            diag("set \(on) FAILED: \(error.localizedDescription)")
            return false
        }
    }

    /// Append to /tmp/sc-mac-diag.log (NSLog isn't captured for this app). Login-item events are rare
    /// (a few lines per session), so no size-bounding is needed here — /tmp is cleared on reboot.
    private static func diag(_ s: String) {
        guard let data = ("[login-item] \(s)\n").data(using: .utf8) else { return }
        let url = URL(fileURLWithPath: "/tmp/sc-mac-diag.log")
        if let h = try? FileHandle(forWritingTo: url) {
            defer { try? h.close() }
            h.seekToEndOfFile(); h.write(data)
        } else {
            try? data.write(to: url)
        }
    }
}
