import Foundation
import XCTest
import SuperconnectCore
@testable import SuperconnectPrivateReverseSink

final class MacPrivateResponderSerialWorkSchedulerTests: XCTestCase {
    func testScheduledWorkIsFIFOAndDoesNotDependOnSchedulerLifetime() {
        let finished = expectation(description: "all scheduled work finished")
        let recorder = LockedIntegerRecorder()
        var scheduler: MacPrivateResponderSerialWorkScheduler? = .init(context: context(owner: 1))

        for value in 0..<64 {
            scheduler?.schedule {
                recorder.append(value)
                if value == 63 { finished.fulfill() }
            }
        }
        scheduler = nil

        wait(for: [finished], timeout: 2)
        XCTAssertEqual(recorder.values, Array(0..<64))
    }

    func testDifferentOwnersHaveIndependentSerialExecutors() {
        let firstOwnerStarted = DispatchSemaphore(value: 0)
        let releaseFirstOwner = DispatchSemaphore(value: 0)
        let secondOwnerFinished = DispatchSemaphore(value: 0)
        let first = MacPrivateResponderSerialWorkScheduler(context: context(owner: 11))
        let second = MacPrivateResponderSerialWorkScheduler(context: context(owner: 12))

        first.schedule {
            firstOwnerStarted.signal()
            _ = releaseFirstOwner.wait(timeout: .now() + 2)
        }
        XCTAssertEqual(firstOwnerStarted.wait(timeout: .now() + 1), .success)
        second.schedule { secondOwnerFinished.signal() }
        let secondResult = secondOwnerFinished.wait(timeout: .now() + 1)
        releaseFirstOwner.signal()

        XCTAssertEqual(secondResult, .success)
    }

    private func context(owner: UInt64) -> MacPrivateSessionControlWireContext {
        .init(
            owner: MacReceiverTransportOwnerID(rawValue: owner)!,
            wireGeneration: MacReceiverWireGeneration(rawValue: owner)!,
            sessionGeneration: PortableSessionGeneration(rawValue: owner)!
        )
    }
}

final class MacPrivateResponderSystemEntropyTests: XCTestCase {
    func testRandomBytesHaveExactRequestedLengthsWithoutFixedOutput() throws {
        let entropy = MacPrivateResponderSystemEntropy()
        let samples = try (0..<8).map { _ in try entropy.randomBytes(count: 32) }

        XCTAssertTrue(samples.allSatisfy { $0.count == 32 })
        XCTAssertGreaterThan(Set(samples).count, 1)
        XCTAssertFalse(samples.allSatisfy { $0 == Data(repeating: 0, count: 32) })
    }

    func testEphemeralScalarIsAcceptedByActiveRustPublicKeyDerivation() throws {
        guard SessionAuthCryptographyProvider.active.backend == .rustCore else {
            throw XCTSkip("active Rust auth backend is disabled")
        }
        let entropy = MacPrivateResponderSystemEntropy()
        let scalar = try entropy.ephemeralP256PrivateScalar()

        XCTAssertEqual(scalar.count, 32)
        XCTAssertEqual(
            try SessionAuthCryptographyProvider.active.publicKey(privateScalar: scalar).count,
            65
        )
    }

    func testInvalidRequestsAndMalformedProviderValuesFailWithTypedErrors() {
        let entropy = MacPrivateResponderSystemEntropy(
            randomBytes: { _ in Data(count: 3) },
            ephemeralPrivateScalar: { Data(count: 31) }
        )

        XCTAssertThrowsError(try entropy.randomBytes(count: 0)) {
            XCTAssertEqual(
                $0 as? MacPrivateResponderSystemEntropyError,
                .invalidRequestedByteCount(0)
            )
        }
        XCTAssertThrowsError(try entropy.randomBytes(count: 12)) {
            XCTAssertEqual(
                $0 as? MacPrivateResponderSystemEntropyError,
                .unexpectedByteCount(expected: 12, actual: 3)
            )
        }
        XCTAssertThrowsError(try entropy.ephemeralP256PrivateScalar()) {
            XCTAssertEqual(
                $0 as? MacPrivateResponderSystemEntropyError,
                .unexpectedPrivateScalarByteCount(actual: 31)
            )
        }
    }
}

private final class LockedIntegerRecorder {
    private let lock = NSLock()
    private var storage = [Int]()

    var values: [Int] {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }

    func append(_ value: Int) {
        lock.lock()
        storage.append(value)
        lock.unlock()
    }
}
