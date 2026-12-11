import Foundation
import Combine

/// Read-only capability source for the one Standard product. Formal composition starts locked and
/// accepts only the opaque result of the portable signature verifier.
public protocol EntitlementProvider: AnyObject {
    var current: Entitlements { get }
    var publisher: AnyPublisher<Entitlements, Never> { get }
}

public final class StandardEntitlementProvider: EntitlementProvider {
    private let subject: CurrentValueSubject<Entitlements, Never>

    public init(_ capabilities: Entitlements = .locked) {
        subject = CurrentValueSubject(capabilities)
    }

    public var current: Entitlements { subject.value }
    public var publisher: AnyPublisher<Entitlements, Never> { subject.eraseToAnyPublisher() }

    public func accept(_ verifiedGrant: VerifiedCommercialGrant) {
        subject.send(.verified(verifiedGrant))
    }

    public func lock() {
        subject.send(.locked)
    }
}

@_cdecl("sc_mac_standard_entitlement_marker_v1")
@inline(never)
public func macStandardEntitlementCompositionMarker() -> UInt32 {
    StandardEntitlementProvider().current == .locked ? 0x5354_4402 : 0
}
