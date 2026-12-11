import CoreGraphics
import SuperconnectPrivateMirrorPrimary
import XCTest
@testable import SuperconnectProducer

final class DisplayCaptureSourceTests: XCTestCase {
    private final class FakeSource: DisplayCaptureSource {
        let displayID: CGDirectDisplayID = 42
        func backingPixelSize() -> (width: Int, height: Int) { (1280, 720) }
        func bounds() -> CGRect { CGRect(x: -1280, y: 0, width: 1280, height: 720) }
    }

    func testProducerAcceptsANonVirtualCaptureSource() {
        let source = FakeSource()
        let producer = Producer(captureSource: source)
        XCTAssertTrue(producer.captureSource === source)
        XCTAssertNil(producer.virtualDisplay)
    }

    func testUnavailableExistingDisplayIsRejected() {
        XCTAssertThrowsError(try ExistingDisplaySource(displayID: UInt32.max)) {
            XCTAssertEqual($0 as? ExistingDisplaySourceError, .unavailable(UInt32.max))
        }
    }
}
