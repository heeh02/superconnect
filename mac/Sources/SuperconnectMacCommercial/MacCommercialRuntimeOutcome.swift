import Foundation
import SuperconnectBaselineEntitlement

public struct MacCommercialVerifiedLicenseV2: Decodable, Equatable, Sendable {
    public enum Validity: String, Decodable, Sendable {
        case online
        case offlineGrace = "offline_grace"
    }

    public let grant: CommercialRuntimeGrant
    public let entitledDirections: Set<CommercialDirectionCapability>
    public let effectiveDirections: Set<CommercialDirectionCapability>
    public let unavailableDirections: Set<CommercialDirectionCapability>
    public let policyRevision: UInt64
    public let availabilityRevision: UInt64
    public let entitlementVersion: UInt64
    public let issuedAt: UInt64
    public let validUntil: UInt64
    public let offlineUntil: UInt64
    public let validity: Validity

    private enum CodingKeys: String, CodingKey, CaseIterable {
        case contract, grant, entitledCapabilities, capabilities, unavailableCapabilities
        case policyRevision, availabilityRevision, entitlementVersion, issuedAt, validUntil
        case offlineUntil, validity
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        guard Set(values.allKeys) == Set(CodingKeys.allCases),
              try values.decode(String.self, forKey: .contract) == "SC-LICENSE-V2-VERIFIED-C-v1",
              let grant = CommercialRuntimeGrant(
                  rawValue: try values.decode(String.self, forKey: .grant)
              ) else {
            throw MacCommercialRuntimeError.invalidOutcome
        }
        let entitled = try Self.directions(values, key: .entitledCapabilities)
        let effective = try Self.directions(values, key: .capabilities)
        let unavailable = try Self.directions(values, key: .unavailableCapabilities)
        let policyRevision = try values.decode(UInt64.self, forKey: .policyRevision)
        let availabilityRevision = try values.decode(UInt64.self, forKey: .availabilityRevision)
        let entitlementVersion = try values.decode(UInt64.self, forKey: .entitlementVersion)
        let issuedAt = try values.decode(UInt64.self, forKey: .issuedAt)
        let validUntil = try values.decode(UInt64.self, forKey: .validUntil)
        let offlineUntil = try values.decode(UInt64.self, forKey: .offlineUntil)
        let validity = try values.decode(Validity.self, forKey: .validity)
        guard policyRevision == 2, availabilityRevision > 0, entitlementVersion > 0,
              issuedAt > 0, validUntil >= issuedAt, offlineUntil >= validUntil,
              effective.isSubset(of: entitled), unavailable == entitled.subtracting(effective)
        else { throw MacCommercialRuntimeError.invalidOutcome }
        self.grant = grant
        entitledDirections = entitled
        effectiveDirections = effective
        unavailableDirections = unavailable
        self.policyRevision = policyRevision
        self.availabilityRevision = availabilityRevision
        self.entitlementVersion = entitlementVersion
        self.issuedAt = issuedAt
        self.validUntil = validUntil
        self.offlineUntil = offlineUntil
        self.validity = validity
    }

    private static func directions(
        _ values: KeyedDecodingContainer<CodingKeys>,
        key: CodingKeys
    ) throws -> Set<CommercialDirectionCapability> {
        let raw = try values.decode([String].self, forKey: key)
        let parsed = raw.compactMap(CommercialDirectionCapability.init(rawValue:))
        guard parsed.count == raw.count, Set(raw).count == raw.count else {
            throw MacCommercialRuntimeError.invalidOutcome
        }
        return Set(parsed)
    }
}

public struct MacCommercialRuntimeAccessSnapshot: Decodable, Equatable, Sendable {
    public let applicationID: String
    public let clientTargetID: String
    public let status: String
    public let capabilities: [String]
    public let issuedAt: UInt64
    public let validUntil: UInt64?
    public let offlineUntil: UInt64?
    public let entitlementVersion: UInt64
    public let policyRevision: UInt64
    public let safeReasonCode: String?
    public let deviceID: String?
    public let licenseEnvelope: String?

    enum CodingKeys: String, CodingKey {
        case applicationID = "applicationId"
        case clientTargetID = "clientTargetId"
        case status, capabilities, issuedAt, validUntil, offlineUntil
        case entitlementVersion, policyRevision, safeReasonCode, deviceID = "deviceId"
        case licenseEnvelope
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        applicationID = try values.decode(String.self, forKey: .applicationID)
        clientTargetID = try values.decode(String.self, forKey: .clientTargetID)
        status = try values.decode(String.self, forKey: .status)
        capabilities = try values.decode([String].self, forKey: .capabilities)
        issuedAt = try values.decode(UInt64.self, forKey: .issuedAt)
        validUntil = try values.decodeIfPresent(UInt64.self, forKey: .validUntil)
        offlineUntil = try values.decodeIfPresent(UInt64.self, forKey: .offlineUntil)
        entitlementVersion = try values.decode(UInt64.self, forKey: .entitlementVersion)
        policyRevision = try values.decode(UInt64.self, forKey: .policyRevision)
        safeReasonCode = try values.decodeIfPresent(String.self, forKey: .safeReasonCode)
        deviceID = try values.decodeIfPresent(String.self, forKey: .deviceID)
        licenseEnvelope = try values.decodeIfPresent(String.self, forKey: .licenseEnvelope)
        guard applicationID == "superconnect",
              clientTargetID == "superconnect.macos.direct",
              ["locked", "active", "grace", "revoked"].contains(status),
              issuedAt > 0,
              !capabilities.isEmpty || status == "locked" || status == "revoked",
              Set(capabilities).count == capabilities.count,
              capabilities.allSatisfy({ !$0.isEmpty && $0.utf8.count <= 128 }),
              licenseEnvelope.map({ !$0.isEmpty && $0.utf8.count <= 32 * 1024 }) ?? true else {
            throw MacCommercialRuntimeError.invalidOutcome
        }
    }
}

public struct MacCommercialRuntimeOutcome: Decodable, Equatable, Sendable {
    public enum State: String, Decodable, Sendable {
        case created
        case requiresHostedFlow = "requires_hosted_flow"
        case pending
        case deviceRequired = "device_required"
        case issuing
        case active
        case grace
        case locked
        case revoked
        case incompatibleSDK = "incompatible_sdk"
    }

    public enum NextAction: Equatable, Sendable {
        case openHostedURL(url: URL, expiresAt: UInt64)
        case signDeviceChallenge(challengeID: String, payloadBase64URL: String, expiresAt: UInt64)
        case wait
        case complete
        case upgradeSDK(minimumVersion: String)
    }

    public let contract: String
    public let runtimeSessionID: String
    public let sessionVersion: UInt64
    public let state: State
    public let access: MacCommercialRuntimeAccessSnapshot
    public let nextAction: NextAction
    public let verifiedLicenseV2: MacCommercialVerifiedLicenseV2?

    public func isAuthorized(for installationID: String) -> Bool {
        (state == .active || state == .grace)
            && (access.status == "active" || access.status == "grace")
            && access.capabilities.contains("screen_cast")
            && access.licenseEnvelope?.isEmpty == false
            && access.deviceID == installationID
    }

    public func isAuthorized(
        for installationID: String,
        configuration: MacCommercialRuntimeConfiguration
    ) -> Bool {
        guard configuration.supportsDirectionLicenseV2 else {
            return isAuthorized(for: installationID)
        }
        guard (state == .active || state == .grace),
              (access.status == "active" || access.status == "grace"),
              access.licenseEnvelope?.isEmpty == false,
              access.deviceID == installationID,
              let verifiedLicenseV2,
              !verifiedLicenseV2.effectiveDirections.isEmpty,
              Set(access.capabilities) == Set(
                  verifiedLicenseV2.effectiveDirections.map(\.rawValue)
              ),
              access.policyRevision == verifiedLicenseV2.policyRevision,
              access.entitlementVersion == verifiedLicenseV2.entitlementVersion,
              access.issuedAt == verifiedLicenseV2.issuedAt,
              access.validUntil == verifiedLicenseV2.validUntil,
              access.offlineUntil == verifiedLicenseV2.offlineUntil,
              (access.status == "grace") == (verifiedLicenseV2.validity == .offlineGrace)
        else { return false }
        return true
    }

    /// SDK 1.1/1.3 validates this tuple against the active ManageAccount cursor before exposing it.
    /// The native consumer repeats the bounded terminal check before mutating its durable fence;
    /// generic revocation, refund and sign-out deliberately do not satisfy it.
    func isExplicitAccountDeletionCompletion(
        command: MacCommercialRuntimeIntent?,
        sdkVersion: String
    ) -> Bool {
        [
            MacCommercialRuntimeConfiguration.legacySDKVersion,
            MacCommercialRuntimeConfiguration.selectedSDKVersion,
        ].contains(sdkVersion)
            && command == .manageAccount
            && state == .revoked
            && access.status == "revoked"
            && access.safeReasonCode == "account_deleted"
            && access.capabilities.isEmpty
            && access.validUntil == nil
            && access.offlineUntil == nil
            && access.entitlementVersion == 0
            && access.policyRevision == 0
            && access.deviceID == nil
            && access.licenseEnvelope == nil
            && nextAction == .complete
    }

    enum CodingKeys: String, CodingKey {
        case contract, runtimeSessionID = "runtimeSessionId", sessionVersion, state, access, nextAction
        case verifiedLicenseV2
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        contract = try values.decode(String.self, forKey: .contract)
        runtimeSessionID = try values.decode(String.self, forKey: .runtimeSessionID)
        sessionVersion = try values.decode(UInt64.self, forKey: .sessionVersion)
        state = try values.decode(State.self, forKey: .state)
        access = try values.decode(MacCommercialRuntimeAccessSnapshot.self, forKey: .access)
        nextAction = try values.decode(NextAction.self, forKey: .nextAction)
        verifiedLicenseV2 = try values.decodeIfPresent(
            MacCommercialVerifiedLicenseV2.self,
            forKey: .verifiedLicenseV2
        )
        guard contract == "COMMERCIAL-SDK-C-OUTCOME-v1",
              !runtimeSessionID.isEmpty, runtimeSessionID.utf8.count <= 256,
              sessionVersion > 0 else {
            throw MacCommercialRuntimeError.invalidOutcome
        }
    }
}

extension MacCommercialRuntimeOutcome.NextAction: Decodable {
    private enum CodingKeys: String, CodingKey {
        case type, url, expiresAt, challengeID = "challengeId"
        case payloadBase64URL = "payloadBase64url", minimumVersion
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        switch try values.decode(String.self, forKey: .type) {
        case "open_hosted_url":
            guard let url = URL(string: try values.decode(String.self, forKey: .url)),
                  url.scheme?.lowercased() == "https" else {
                throw MacCommercialRuntimeError.invalidOutcome
            }
            self = .openHostedURL(
                url: url,
                expiresAt: try values.decode(UInt64.self, forKey: .expiresAt)
            )
        case "sign_device_challenge":
            self = .signDeviceChallenge(
                challengeID: try values.decode(String.self, forKey: .challengeID),
                payloadBase64URL: try values.decode(String.self, forKey: .payloadBase64URL),
                expiresAt: try values.decode(UInt64.self, forKey: .expiresAt)
            )
        case "wait": self = .wait
        case "complete": self = .complete
        case "upgrade_sdk":
            self = .upgradeSDK(minimumVersion: try values.decode(String.self, forKey: .minimumVersion))
        default:
            throw MacCommercialRuntimeError.invalidOutcome
        }
    }
}
