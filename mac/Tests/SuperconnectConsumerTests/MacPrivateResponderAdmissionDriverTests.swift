import XCTest
import SuperconnectCore
@testable import SuperconnectPrivateReverseSink

final class MacPrivateResponderAdmissionDriverTests: XCTestCase {
    func testClaimPromotesOnlyExactOwnerAndReturnsOwnerScopedClaim() throws {
        let transport = FakeAdmissionTransport()
        let generation = PortableSessionGeneration(rawValue: 41)!
        let owner = MacReceiverTransportOwnerID(rawValue: 7)!
        let driver = MacPrivateResponderAdmissionDriver(
            generation: generation,
            owner: owner,
            transport: transport
        )
        let context = MacPrivateResponderOperationContext(
            generation: generation,
            operation: PortableSessionOperationID(rawValue: 5)!
        )
        var result: MacPrivateResponderOperationCompletion<PortableSessionAdmissionClaimID>?

        driver.claim(context: context, peer: "pad-host") { result = $0 }
        XCTAssertEqual(transport.authenticationOwners, [owner])
        XCTAssertNil(result)

        transport.completeAuthentication(.applied)
        XCTAssertEqual(result?.context, context)
        XCTAssertEqual(try result?.result.get().rawValue, owner.rawValue)
        transport.repeatAuthentication(.applied)
        XCTAssertEqual(transport.authenticationCallbackCount, 2)
        XCTAssertEqual(try result?.result.get().rawValue, owner.rawValue)
    }

    func testStaleDuplicateAndFailedClaimsCannotPromoteOrAlias() throws {
        let transport = FakeAdmissionTransport()
        let generation = PortableSessionGeneration(rawValue: 41)!
        let driver = MacPrivateResponderAdmissionDriver(
            generation: generation,
            owner: MacReceiverTransportOwnerID(rawValue: 7)!,
            transport: transport
        )
        let stale = MacPrivateResponderOperationContext(
            generation: PortableSessionGeneration(rawValue: 42)!,
            operation: PortableSessionOperationID(rawValue: 5)!
        )
        var staleResult: Result<PortableSessionAdmissionClaimID, MacPrivateResponderPlatformError>?
        driver.claim(context: stale, peer: "pad-host") { staleResult = $0.result }
        XCTAssertThrowsError(try staleResult?.get())
        XCTAssertTrue(transport.authenticationOwners.isEmpty)

        let current = MacPrivateResponderOperationContext(
            generation: generation,
            operation: PortableSessionOperationID(rawValue: 6)!
        )
        var firstResult: Result<PortableSessionAdmissionClaimID, MacPrivateResponderPlatformError>?
        var duplicateResult: Result<PortableSessionAdmissionClaimID, MacPrivateResponderPlatformError>?
        driver.claim(context: current, peer: "pad-host") { firstResult = $0.result }
        driver.claim(context: current, peer: "pad-host") { duplicateResult = $0.result }
        XCTAssertEqual(transport.authenticationOwners.count, 1)
        XCTAssertThrowsError(try duplicateResult?.get())

        transport.completeAuthentication(.ownerUnavailable)
        XCTAssertThrowsError(try firstResult?.get())

        var retryResult: Result<PortableSessionAdmissionClaimID, MacPrivateResponderPlatformError>?
        driver.claim(context: current, peer: "pad-host") { retryResult = $0.result }
        XCTAssertEqual(transport.authenticationOwners.count, 1)
        XCTAssertThrowsError(try retryResult?.get())
    }

    func testReleaseRequiresMatchingGenerationAndClaimAndIsIdempotent() throws {
        let transport = FakeAdmissionTransport()
        let generation = PortableSessionGeneration(rawValue: 41)!
        let owner = MacReceiverTransportOwnerID(rawValue: 7)!
        let driver = MacPrivateResponderAdmissionDriver(
            generation: generation,
            owner: owner,
            transport: transport
        )
        let context = MacPrivateResponderOperationContext(
            generation: generation,
            operation: PortableSessionOperationID(rawValue: 5)!
        )
        var claim: PortableSessionAdmissionClaimID?
        driver.claim(context: context, peer: "pad-host") { claim = try? $0.result.get() }
        transport.completeAuthentication(.applied)
        let accepted = try XCTUnwrap(claim)

        driver.release(
            generation: PortableSessionGeneration(rawValue: 42)!,
            claim: accepted
        )
        driver.release(
            generation: generation,
            claim: PortableSessionAdmissionClaimID(rawValue: 8)!
        )
        XCTAssertTrue(transport.releaseOwners.isEmpty)

        driver.release(generation: generation, claim: accepted)
        driver.release(generation: generation, claim: accepted)
        XCTAssertEqual(transport.releaseOwners, [owner])
        transport.completeRelease(.applied)
        driver.release(generation: generation, claim: accepted)
        XCTAssertEqual(transport.releaseOwners, [owner])
    }
}

private final class FakeAdmissionTransport: MacReceiverTransportAdmissionControlling {
    var authenticationOwners = [MacReceiverTransportOwnerID]()
    var releaseOwners = [MacReceiverTransportOwnerID]()
    private var authenticationCompletion: ((MacReceiverTransportCommandResult) -> Void)?
    private var lastAuthenticationCompletion: ((MacReceiverTransportCommandResult) -> Void)?
    private var releaseCompletion: ((MacReceiverTransportCommandResult) -> Void)?
    var authenticationCallbackCount = 0

    func authenticationCompleted(
        for owner: MacReceiverTransportOwnerID,
        completion: ((MacReceiverTransportCommandResult) -> Void)?
    ) {
        authenticationOwners.append(owner)
        authenticationCompletion = completion
        lastAuthenticationCompletion = completion
    }

    func release(
        owner: MacReceiverTransportOwnerID,
        completion: ((MacReceiverTransportCommandResult) -> Void)?
    ) {
        releaseOwners.append(owner)
        releaseCompletion = completion
    }

    func completeAuthentication(_ result: MacReceiverTransportCommandResult) {
        let completion = authenticationCompletion
        authenticationCompletion = nil
        authenticationCallbackCount += 1
        completion?(result)
    }

    func repeatAuthentication(_ result: MacReceiverTransportCommandResult) {
        authenticationCallbackCount += 1
        lastAuthenticationCompletion?(result)
    }

    func completeRelease(_ result: MacReceiverTransportCommandResult) {
        let completion = releaseCompletion
        releaseCompletion = nil
        completion?(result)
    }
}
