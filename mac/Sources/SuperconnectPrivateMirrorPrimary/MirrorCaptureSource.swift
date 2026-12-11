import CoreGraphics
import Foundation
import SuperconnectProducer

public enum ExistingDisplaySourceError: LocalizedError, Equatable {
    case unavailable(CGDirectDisplayID)

    public var errorDescription: String? {
        switch self {
        case .unavailable(let id): return "display \(id) is not active or has no current mode"
        }
    }
}

/// A non-owning source for paid mirror mode. Its lifetime never mutates the user's display layout.
public final class ExistingDisplaySource: DisplayCaptureSource {
    public let displayID: CGDirectDisplayID

    public init(displayID: CGDirectDisplayID) throws {
        guard CGDisplayIsActive(displayID) != 0, CGDisplayCopyDisplayMode(displayID) != nil else {
            throw ExistingDisplaySourceError.unavailable(displayID)
        }
        self.displayID = displayID
    }

    /// Resolve the physical display to mirror at pipeline construction time, never from stale state.
    public static func currentMain() throws -> ExistingDisplaySource {
        try ExistingDisplaySource(displayID: CGMainDisplayID())
    }

    public func backingPixelSize() -> (width: Int, height: Int) {
        guard let mode = CGDisplayCopyDisplayMode(displayID) else {
            return (Int(CGDisplayPixelsWide(displayID)), Int(CGDisplayPixelsHigh(displayID)))
        }
        return (mode.pixelWidth, mode.pixelHeight)
    }

    public func bounds() -> CGRect {
        CGDisplayBounds(displayID)
    }
}
