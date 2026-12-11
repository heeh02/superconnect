import Foundation

/// Standard Mac exposes the receiver workspace only for an authorized all-device grant. This
/// contract records the host UI implementation; physical-device evidence remains a separate gate.
enum MacStandardGUIContract {
    static let receiverFullscreenStatus = "IMPLEMENTED"
    static let receiverFullscreenReason =
        "standard Mac receiver preview/fullscreen edge exit is implemented for all-device; device evidence remains pending"

    /// A pointer must intentionally approach the fullscreen trailing edge before the exit control
    /// is shown. Keeping the threshold here makes the view and its host-testable policy agree.
    static let receiverFullscreenExitEdgeWidth = 120.0

    static func shouldRevealReceiverFullscreenExitControl(
        pointerX: Double,
        width: Double
    ) -> Bool {
        guard pointerX.isFinite, width.isFinite, width > 0 else { return false }
        return pointerX >= max(0, width - receiverFullscreenExitEdgeWidth)
            && pointerX <= width
    }
}
