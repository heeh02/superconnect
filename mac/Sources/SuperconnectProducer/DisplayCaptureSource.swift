import CoreGraphics
import Foundation

/// The minimum display contract required by capture, encoding, and input coordinate mapping.
///
/// A source may own a Superconnect virtual display (extension/primary) or refer to an existing
/// physical display (mirror). Producer depends on this protocol instead of deciding display topology.
public protocol DisplayCaptureSource: AnyObject {
    var displayID: CGDirectDisplayID { get }
    func backingPixelSize() -> (width: Int, height: Int)
    func bounds() -> CGRect
}

extension VirtualDisplay: DisplayCaptureSource {}
