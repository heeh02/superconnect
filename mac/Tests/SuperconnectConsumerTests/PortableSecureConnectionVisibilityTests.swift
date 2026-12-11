import Foundation
import XCTest
import SuperconnectCore

/// External-target compile contract for the canonical secure-connection adapter.
final class PortableSecureConnectionVisibilityTests: XCTestCase {
    func testCanonicalSurfaceIsVisibleToConsumerTarget() throws {
        let generation = try XCTUnwrap(PortableSessionGeneration(rawValue: 41))
        let operation = try XCTUnwrap(PortableSessionOperationID(rawValue: 10))
        let artifact = try XCTUnwrap(PortableSessionArtifactID(rawValue: 60))
        let configuration = PortableSessionConfiguration(
            generation: generation,
            firstOperationID: operation,
            localEnrollmentKey: artifact,
            side: .responder,
            mediaRole: .receiver,
            origin: .mutualAuthenticationRequired,
            localIdentity: try PortableSessionIdentity("mac-receiver")
        )
        let runtime = try PortableSecureConnectionRuntime(configuration: configuration)
        XCTAssertEqual(try runtime.snapshot().generation, generation)
        XCTAssertEqual(try runtime.phase(), .idle)

        // Bind every operation as a value instead of manufacturing invalid reducer transitions.
        // This test proves that a sibling target can compile against the whole narrow surface; the
        // behavioral state-machine tests remain in SuperconnectCoreTests.
        let observe: (Int?) throws -> [PortableSecureConnectionEffect] =
            runtime.observeRecordVersion
        let apply: (PortableSessionEvent) throws -> [PortableSecureConnectionEffect] = runtime.apply
        let prepare: (
            PortableSessionOperationID, Data?, Data?, Data?
        ) throws -> [PortableSecureConnectionEffect] = runtime.recordMaterialPrepared
        let activate: (
            PortableSessionOperationID, Bool
        ) throws -> [PortableSecureConnectionEffect] = runtime.recordsActivated
        let effects: () throws -> [PortableSecureConnectionEffect] = runtime.takeEffects
        let seal: (UInt8, UInt8, Data) throws -> Data = runtime.sealFrame
        let push: (Data) throws -> [PortableSecureInboundFrame] = runtime.push
        let buffered: () throws -> [PortableSecureInboundFrame] = runtime.pushBuffered
        _ = (observe, apply, prepare, activate, effects, seal, push, buffered)
        _ = PortableSecureConnectionError.coreUnavailable
        _ = PortableSecureConnectionEffect.self
        _ = PortableSecureConnectionSnapshot.self
        _ = PortableSecureInboundFrame.self
    }
}
