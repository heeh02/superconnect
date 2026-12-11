import CoreGraphics
import XCTest
import SuperconnectCore
@testable import superconnect_app_standard

final class MacRemoteInputDriverTests: XCTestCase {
    private final class FakeInjector: MacInputInjecting {
        var events = [InputEvent]()
        var texts = [String]()
        var releaseCount = 0

        func inject(_ event: InputEvent) { events.append(event) }
        func injectText(_ text: String) { texts.append(text) }
        func releaseAll() { releaseCount += 1 }
    }

    func testRemoteControlRoutesOnlyCurrentGenerationThroughCore() {
        guard PortableInputOwnershipRuntime.usesPortableCore else { return }
        let injector = FakeInjector()
        let driver = MacRemoteInputDriver(makeInjector: { _ in injector })
        driver.install(displayID: 1, policy: .remoteControl, generation: 4)
        let event = InputEvent(type: InputType.touchMove.rawValue, x: 0.25, y: 0.75)

        driver.handle(InputCodec.encode(event), policy: .remoteControl, generation: 3)
        driver.handle(InputCodec.encode(event), policy: .remoteControl, generation: 4)
        driver.handleText("a", policy: .remoteControl, generation: 4)

        XCTAssertEqual(injector.events, [event])
        XCTAssertEqual(injector.texts, ["a"])
    }

    func testViewOnlyNeverConstructsOrUsesInputDriver() {
        guard PortableInputOwnershipRuntime.usesPortableCore else { return }
        var constructionCount = 0
        let driver = MacRemoteInputDriver(makeInjector: { _ in
            constructionCount += 1
            return FakeInjector()
        })

        driver.install(displayID: 1, policy: .viewOnly, generation: 1)
        driver.handle(
            InputCodec.encode(InputEvent(type: InputType.keyDown.rawValue, keyCode: 12)),
            policy: .viewOnly,
            generation: 1
        )
        XCTAssertEqual(constructionCount, 0)
    }

    func testResetReleasesDriverAndOldGenerationCannotResume() {
        guard PortableInputOwnershipRuntime.usesPortableCore else { return }
        let injector = FakeInjector()
        let driver = MacRemoteInputDriver(makeInjector: { _ in injector })
        driver.install(displayID: 1, policy: .remoteControl, generation: 9)

        driver.reset()
        driver.handleText("stale", policy: .remoteControl, generation: 9)

        XCTAssertEqual(injector.releaseCount, 1)
        XCTAssertTrue(injector.texts.isEmpty)
    }

    func testSameSessionDisplayRebuildPreservesOwnershipWithNewDriver() {
        guard PortableInputOwnershipRuntime.usesPortableCore else { return }
        let first = FakeInjector()
        let second = FakeInjector()
        var injectors = [first, second]
        let driver = MacRemoteInputDriver(makeInjector: { _ in injectors.removeFirst() })
        driver.install(displayID: 1, policy: .remoteControl, generation: 12)
        driver.install(displayID: 2, policy: .remoteControl, generation: 12)

        driver.handleText("new display", policy: .remoteControl, generation: 12)

        XCTAssertEqual(first.releaseCount, 1)
        XCTAssertTrue(first.texts.isEmpty)
        XCTAssertEqual(second.texts, ["new display"])
    }
}
