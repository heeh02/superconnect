import Foundation

/// The only two runtime grants issued by SC-LICENSE-v1/v2. Prices and Store product identifiers are
/// intentionally absent. The ¥666 requirement service never produces a runtime grant.
public enum CommercialRuntimeGrant: String, Codable, Equatable, Sendable {
    case supporter
    case allDevice = "all-device"
}

/// One signed, effective casting direction from SC-LICENSE-v2. The value remains outside Core,
/// wire and peer capabilities. A value type (rather than an enum) preserves exact historical or
/// future platform names while still rejecting generic capabilities such as `screen_cast`.
public struct CommercialDirectionCapability: RawRepresentable, Codable, Hashable, Sendable {
    public let rawValue: String

    public init?(rawValue: String) {
        let fields = rawValue.split(separator: ".", omittingEmptySubsequences: false)
        guard fields.count == 4,
              fields[0] == "screen_cast", fields[1] == "direction",
              Self.validPlatform(fields[2]), Self.validPlatform(fields[3]),
              fields[2] != fields[3] else { return nil }
        self.rawValue = rawValue
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let value = try container.decode(String.self)
        guard let parsed = Self(rawValue: value) else {
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "invalid commercial direction capability"
            )
        }
        self = parsed
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

    public var sourcePlatform: String {
        String(rawValue.split(separator: ".")[2])
    }

    public var receiverPlatform: String {
        String(rawValue.split(separator: ".")[3])
    }

    public static let macOSToWindows = Self(rawValue: "screen_cast.direction.macos.windows")!
    public static let macOSToHarmonyOS = Self(rawValue: "screen_cast.direction.macos.harmonyos")!
    public static let macOSToAndroid = Self(rawValue: "screen_cast.direction.macos.android")!
    public static let windowsToMacOS = Self(rawValue: "screen_cast.direction.windows.macos")!
    public static let windowsToHarmonyOS = Self(rawValue: "screen_cast.direction.windows.harmonyos")!
    public static let windowsToAndroid = Self(rawValue: "screen_cast.direction.windows.android")!
    public static let harmonyOSToMacOS = Self(rawValue: "screen_cast.direction.harmonyos.macos")!
    public static let harmonyOSToWindows = Self(rawValue: "screen_cast.direction.harmonyos.windows")!
    public static let harmonyOSToAndroid = Self(rawValue: "screen_cast.direction.harmonyos.android")!
    public static let androidToMacOS = Self(rawValue: "screen_cast.direction.android.macos")!
    public static let androidToWindows = Self(rawValue: "screen_cast.direction.android.windows")!
    public static let androidToHarmonyOS = Self(rawValue: "screen_cast.direction.android.harmonyos")!

    private static func validPlatform(_ value: Substring) -> Bool {
        !value.isEmpty && value.utf8.count <= 32 && value.utf8.allSatisfy {
            ($0 >= 0x61 && $0 <= 0x7a) || ($0 >= 0x30 && $0 <= 0x39) || $0 == 0x2d
        }
    }
}

/// Generic local product capabilities projected at the composition root after a signed commercial
/// grant has been verified. Protocol, Rust Session and peer capability exchange never see this type.
public struct Entitlements: Codable, Equatable, Sendable {
    public let commercialGrant: CommercialRuntimeGrant?
    public let castingAuthorized: Bool
    public let mirrorDisplay: Bool
    public let lowLatency: Bool
    public let symmetricRoles: Bool
    public let primaryDisplay: Bool
    /// nil is the retained SC-LICENSE-v1/internal compatibility path. A non-nil set is the exact
    /// SDK-verified SC-LICENSE-v2 effective `cap`; entitlement/unavailable sets never enter here.
    public let effectiveDirectionCapabilities: Set<CommercialDirectionCapability>?

    public init(
        commercialGrant: CommercialRuntimeGrant?,
        castingAuthorized: Bool,
        mirrorDisplay: Bool,
        lowLatency: Bool,
        symmetricRoles: Bool,
        primaryDisplay: Bool,
        effectiveDirectionCapabilities: Set<CommercialDirectionCapability>? = nil
    ) {
        self.commercialGrant = commercialGrant
        self.castingAuthorized = castingAuthorized
        self.mirrorDisplay = mirrorDisplay
        self.lowLatency = lowLatency
        self.symmetricRoles = symmetricRoles
        self.primaryDisplay = primaryDisplay
        self.effectiveDirectionCapabilities = effectiveDirectionCapabilities
    }

    public static let locked = Entitlements(
        commercialGrant: nil,
        castingAuthorized: false,
        mirrorDisplay: false,
        lowLatency: false,
        symmetricRoles: false,
        primaryDisplay: false,
        effectiveDirectionCapabilities: nil
    )

    public static let supporter = Entitlements(
        commercialGrant: .supporter,
        castingAuthorized: true,
        mirrorDisplay: true,
        lowLatency: true,
        symmetricRoles: false,
        primaryDisplay: true,
        effectiveDirectionCapabilities: nil
    )

    public static let allDevice = Entitlements(
        commercialGrant: .allDevice,
        castingAuthorized: true,
        mirrorDisplay: true,
        lowLatency: true,
        symmetricRoles: true,
        primaryDisplay: true,
        effectiveDirectionCapabilities: nil
    )

    /// Source compatibility for tests and already-authored product code. Formal composition roots
    /// must start with `.locked` and accept only a `VerifiedCommercialGrant`.
    public static let standard = supporter

    public static func verified(_ grant: CommercialRuntimeGrant) -> Entitlements {
        switch grant {
        case .supporter: return .supporter
        case .allDevice: return .allDevice
        }
    }

    static func verified(_ grant: VerifiedCommercialGrant) -> Entitlements {
        guard let directions = grant.effectiveDirectionCapabilities else {
            return verified(grant.grant)
        }
        let active = !directions.isEmpty
        let allDevice = grant.grant == .allDevice
        return Entitlements(
            commercialGrant: grant.grant,
            castingAuthorized: active,
            mirrorDisplay: active,
            lowLatency: active,
            symmetricRoles: allDevice && directions.contains { $0.receiverPlatform == "macos" },
            primaryDisplay: active,
            effectiveDirectionCapabilities: directions
        )
    }

    public var sourceRoleAuthorized: Bool {
        guard castingAuthorized else { return false }
        guard let directions = effectiveDirectionCapabilities else { return true }
        return directions.contains { $0.sourcePlatform == "macos" }
    }

    public var receiverRoleAuthorized: Bool {
        guard castingAuthorized, commercialGrant == .allDevice else { return false }
        // The current Mac receiver is a generic TCP listener. It has no native endpoint fact that
        // can bind an authenticated source to the source platform named by SC-LICENSE-v2, so a
        // signed incoming direction remains inspection data rather than runtime authority. Keep
        // every v2 receiver path closed until pairing/discovery supplies that trustworthy fact.
        guard effectiveDirectionCapabilities == nil else { return false }
        return symmetricRoles
    }
}
