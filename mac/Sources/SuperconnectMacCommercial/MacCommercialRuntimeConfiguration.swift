import Foundation
import Security

/// The operator-provided runtime file is the SDK's C configuration contract. It deliberately does
/// not carry a device identity: installationId and the public-key thumbprint are native-owned facts
/// bound to the same persistent P-256 key.
public struct MacCommercialRuntimeConfiguration: Equatable, Sendable {
    public let serviceOrigin: String
    public let applicationID: String
    public let clientTargetID: String
    public let environment: String
    public let sdkName: String
    public let sdkVersion: String
    public let sdkPlatform: String
    public let trustedHostedFlowOrigins: [String]
    private let licenseV2Trust: LicenseV2Trust?

    public enum LoadResult: Equatable, Sendable {
        case absent
        case malformed
        case configured(MacCommercialRuntimeConfiguration)
    }

    private struct SDK: Codable, Equatable {
        let name: String
        let version: String
        let platform: String
    }

    private struct LicenseV2VerificationKey: Codable, Equatable {
        let keyId: String
        let publicKeySec1Base64Url: String
        let verifyFrom: UInt64
        let verifyUntil: UInt64
    }

    private struct LicenseV2Trust: Codable, Equatable {
        let tokenType: String
        let issuer: String
        let audience: String
        let policyRevision: UInt64
        let verificationKeys: [LicenseV2VerificationKey]
    }

    private struct OperatorFile: Decodable, Equatable {
        let contract: String
        let serviceOrigin: String
        let applicationId: String
        let clientTargetId: String
        let environment: String
        let sdk: SDK
        let trustedHostedFlowOrigins: [String]
        let licenseV2Trust: LicenseV2Trust?

        private enum CodingKeys: String, CodingKey, CaseIterable {
            case contract, serviceOrigin, applicationId, clientTargetId, environment, sdk
            case trustedHostedFlowOrigins, licenseV2Trust
        }

        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            let present = Set(values.allKeys)
            let required = Set(CodingKeys.allCases).subtracting([.licenseV2Trust])
            guard required.isSubset(of: present),
                  present.isSubset(of: Set(CodingKeys.allCases)) else {
                throw MacCommercialRuntimeError.invalidConfiguration
            }
            contract = try values.decode(String.self, forKey: .contract)
            serviceOrigin = try values.decode(String.self, forKey: .serviceOrigin)
            applicationId = try values.decode(String.self, forKey: .applicationId)
            clientTargetId = try values.decode(String.self, forKey: .clientTargetId)
            environment = try values.decode(String.self, forKey: .environment)
            sdk = try values.decode(SDK.self, forKey: .sdk)
            trustedHostedFlowOrigins = try values.decode(
                [String].self,
                forKey: .trustedHostedFlowOrigins
            )
            licenseV2Trust = try values.decodeIfPresent(
                LicenseV2Trust.self,
                forKey: .licenseV2Trust
            )
        }
    }

    private struct Device: Codable {
        let installationId: String
        let publicKeyThumbprint: String
    }

    private struct SDKFile: Codable {
        let contract: String
        let serviceOrigin: String
        let applicationId: String
        let clientTargetId: String
        let environment: String
        let sdk: SDK
        let device: Device
        let trustedHostedFlowOrigins: [String]
        let licenseV2Trust: LicenseV2Trust?
    }

    static let contract = "COMMERCIAL-SDK-C-v1"
    static let expectedApplicationID = "superconnect"
    static let expectedClientTargetID = "superconnect.macos.direct"
    static let expectedLicenseAudience = "com.superconnect.mac"
    static let selectedSDKName = "commercial-sdk-c"
    static let selectedSDKVersion = "1.3.0"
    static let legacySDKVersion = "1.1.0"
    static let selectedSDKPlatform = "macos"
    static let selectedProductionOrigin = "https://commercial.geminihe.org"
    static let selectedSandboxOrigin = "https://sandbox-commercial.geminihe.org"
    private static let productionKeyID = "commercial-superconnect-production-1"
    private static let productionPublicKey =
        "BMDUeXxJRgRWAnLKAh348RX-HjozXhc4mALIspf0IkbUMdhGdaK__N4FoxJTekGivL2Ga1ssC4mSZf9FnnwN_WI"
    private static let sandboxKeyID = "commercial-superconnect-sandbox-1"
    private static let sandboxPublicKey =
        "BM2dLkAoqgnUZ_4d0W2sNvQCZR3UlihzhGpUr6v_H7BbkKT0_A4jyoONegsgkindEfTyAHZ_gWFL_r2I-MsL2Mk"
    // Frozen inspection input only. These bounds do not authorize a deployment rotation schedule.
    private static let selectedVerifyFrom: UInt64 = 1
    private static let selectedVerifyUntil: UInt64 = 4_102_444_800

    var supportsDirectionLicenseV2: Bool {
        sdkName == Self.selectedSDKName
            && sdkVersion == Self.selectedSDKVersion
            && sdkPlatform == Self.selectedSDKPlatform
            && licenseV2Trust != nil
    }

    var supportsExplicitAccountDeletion: Bool {
        sdkName == Self.selectedSDKName
            && [Self.legacySDKVersion, Self.selectedSDKVersion].contains(sdkVersion)
            && sdkPlatform == Self.selectedSDKPlatform
    }

    private init(file: OperatorFile) throws {
        guard file.contract == Self.contract,
              file.applicationId == Self.expectedApplicationID,
              file.clientTargetId == Self.expectedClientTargetID,
              ["production", "sandbox"].contains(file.environment),
              Self.validSDK(file.sdk),
              let serviceOrigin = Self.validOrigin(file.serviceOrigin),
              !file.trustedHostedFlowOrigins.isEmpty,
              file.trustedHostedFlowOrigins.allSatisfy({ Self.validOrigin($0) != nil }) else {
            throw MacCommercialRuntimeError.invalidConfiguration
        }
        let trustedOrigins = file.trustedHostedFlowOrigins.map {
            Self.validOrigin($0)!
        }
        guard trustedOrigins == [serviceOrigin] else {
            throw MacCommercialRuntimeError.invalidConfiguration
        }
        if file.environment == "production" {
            guard serviceOrigin == Self.selectedProductionOrigin,
                  trustedOrigins == [Self.selectedProductionOrigin] else {
                throw MacCommercialRuntimeError.invalidConfiguration
            }
        }
        if file.sdk.version == Self.selectedSDKVersion {
            guard let trust = file.licenseV2Trust,
                  Self.validDirectionTrust(
                      trust,
                      environment: file.environment,
                      serviceOrigin: serviceOrigin
                  ) else {
                throw MacCommercialRuntimeError.invalidConfiguration
            }
        } else if file.licenseV2Trust != nil {
            throw MacCommercialRuntimeError.invalidConfiguration
        }
        self.serviceOrigin = serviceOrigin
        applicationID = file.applicationId
        clientTargetID = file.clientTargetId
        environment = file.environment
        sdkName = file.sdk.name
        sdkVersion = file.sdk.version
        sdkPlatform = file.sdk.platform
        trustedHostedFlowOrigins = trustedOrigins
        licenseV2Trust = file.licenseV2Trust
    }

    public static func load(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        fileManager: FileManager = .default,
        bundle: Bundle = .main,
        applicationSupportURL: URL? = nil
    ) -> LoadResult {
        let appSupportURL = applicationSupportURL
            ?? fileManager.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Application Support/Superconnect/commercial-runtime-config.json")
        let selectedURL: URL?
        if let explicitPath = environment["SC_MAC_COMMERCIAL_RUNTIME_CONFIG"], !explicitPath.isEmpty {
            selectedURL = URL(fileURLWithPath: explicitPath)
        } else if fileManager.fileExists(atPath: appSupportURL.path) {
            selectedURL = appSupportURL
        } else {
            selectedURL = bundle.url(
                forResource: "commercial-runtime-config",
                withExtension: "json"
            )
        }
        guard let selectedURL,
              fileManager.fileExists(atPath: selectedURL.path) else { return .absent }
        let allowedKeys: Set<String> = [
            "contract", "serviceOrigin", "applicationId", "clientTargetId", "environment", "sdk",
            "trustedHostedFlowOrigins", "licenseV2Trust",
        ]
        guard let data = try? Data(contentsOf: selectedURL),
              data.count <= 16 * 1024,
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              Set(object.keys).isSubset(of: allowedKeys),
              Set(object.keys).isSuperset(of: allowedKeys.subtracting(["licenseV2Trust"])),
              validOperatorShape(object),
              let file = try? JSONDecoder().decode(OperatorFile.self, from: data),
              let result = try? Self(file: file) else {
            return .malformed
        }
        return .configured(result)
    }

    func sdkJSON(installationID: String, publicKeyThumbprint: String) throws -> Data {
        guard !installationID.isEmpty, installationID.utf8.count <= 256,
              publicKeyThumbprint.utf8.count >= 43,
              publicKeyThumbprint.utf8.count <= 128 else {
            throw MacCommercialRuntimeError.invalidDeviceIdentity
        }
        let file = SDKFile(
            contract: Self.contract,
            serviceOrigin: serviceOrigin,
            applicationId: applicationID,
            clientTargetId: clientTargetID,
            environment: environment,
            sdk: SDK(name: sdkName, version: sdkVersion, platform: sdkPlatform),
            device: Device(
                installationId: installationID,
                publicKeyThumbprint: publicKeyThumbprint
            ),
            trustedHostedFlowOrigins: trustedHostedFlowOrigins,
            licenseV2Trust: licenseV2Trust
        )
        return try JSONEncoder().encode(file)
    }

    func trusts(_ url: URL) -> Bool {
        guard let origin = Self.origin(of: url) else { return false }
        return trustedHostedFlowOrigins.contains(origin)
    }

    private static func validSDK(_ sdk: SDK) -> Bool {
        sdk.name == selectedSDKName
            && [legacySDKVersion, selectedSDKVersion].contains(sdk.version)
            && sdk.platform == selectedSDKPlatform
    }

    private static func validOperatorShape(_ object: [String: Any]) -> Bool {
        guard let sdk = object["sdk"] as? [String: Any],
              Set(sdk.keys) == ["name", "version", "platform"] else { return false }
        guard let trust = object["licenseV2Trust"] else { return true }
        guard let trust = trust as? [String: Any],
              Set(trust.keys) == [
                  "tokenType", "issuer", "audience", "policyRevision", "verificationKeys",
              ],
              let keys = trust["verificationKeys"] as? [[String: Any]],
              keys.allSatisfy({
                  Set($0.keys) == [
                      "keyId", "publicKeySec1Base64Url", "verifyFrom", "verifyUntil",
                  ]
              }) else { return false }
        return true
    }

    private static func validDirectionTrust(
        _ trust: LicenseV2Trust,
        environment: String,
        serviceOrigin: String
    ) -> Bool {
        guard trust.tokenType == "SC-LICENSE-v2",
              trust.issuer == serviceOrigin,
              trust.audience == expectedLicenseAudience,
              trust.policyRevision == 2,
              trust.verificationKeys.count == 1,
              Set(trust.verificationKeys.map(\.keyId)).count == trust.verificationKeys.count,
              trust.verificationKeys.allSatisfy({ key in
                  !key.keyId.isEmpty && key.keyId.utf8.count <= 128
                      && key.verifyFrom == selectedVerifyFrom
                      && key.verifyUntil == selectedVerifyUntil
                      && validP256Key(key.publicKeySec1Base64Url)
              }) else { return false }
        let expected: (origin: String, id: String, key: String)
        switch environment {
        case "production":
            expected = (selectedProductionOrigin, productionKeyID, productionPublicKey)
        case "sandbox":
            expected = (selectedSandboxOrigin, sandboxKeyID, sandboxPublicKey)
        default:
            return false
        }
        guard serviceOrigin == expected.origin, let only = trust.verificationKeys.first else {
            return false
        }
        return only.keyId == expected.id && only.publicKeySec1Base64Url == expected.key
    }

    private static func validP256Key(_ value: String) -> Bool {
        guard !value.isEmpty, !value.contains("=") else { return false }
        var standard = value.replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        standard.append(String(repeating: "=", count: (4 - standard.count % 4) % 4))
        guard let decoded = Data(base64Encoded: standard), decoded.count == 65 else { return false }
        return decoded.first == 0x04
    }

    private static func validOrigin(_ value: String) -> String? {
        guard let url = URL(string: value),
              url.scheme?.lowercased() == "https",
              let host = url.host, !host.isEmpty,
              url.user == nil, url.password == nil,
              url.query == nil, url.fragment == nil,
              (url.path.isEmpty || url.path == "/") else {
            return nil
        }
        var components = URLComponents()
        components.scheme = "https"
        components.host = host.lowercased()
        components.port = url.port
        return components.string
    }

    private static func origin(of url: URL) -> String? {
        guard url.scheme?.lowercased() == "https",
              let host = url.host, !host.isEmpty,
              url.user == nil, url.password == nil else {
            return nil
        }
        var components = URLComponents()
        components.scheme = "https"
        components.host = host.lowercased()
        components.port = url.port
        return components.string
    }
}

public enum MacCommercialRuntimeError: Error, Equatable {
    case invalidConfiguration
    case invalidDeviceIdentity
    case sdkUnavailable
    case sdkStatus(Int32)
    case invalidOutcome
}

private struct MacCommercialRuntimeInstallationRecord: Codable {
    let installationID: String
    let publicKeyThumbprint: String
}

/// Owns the opaque installation ID. A thumbprint mismatch means the Keychain P-256 key was
/// replaced, so the installation ID rotates with it rather than silently binding a new key to an
/// old installation identity.
final class MacCommercialRuntimeInstallationStore {
    private let service = "com.superconnect.commercial.runtime-installation.v1"
    private let account = "com.superconnect.mac"

    func loadOrCreate(for identity: MacCommercialDeviceIdentity) throws -> String {
        let thumbprint = identity.thumbprintSHA256.scBase64URL
        if let record = load(), record.publicKeyThumbprint == thumbprint,
           Self.validInstallationID(record.installationID) {
            return record.installationID
        }
        var random = Data(repeating: 0, count: 32)
        guard random.withUnsafeMutableBytes({ bytes in
            SecRandomCopyBytes(kSecRandomDefault, bytes.count, bytes.baseAddress!) == errSecSuccess
        }) else {
            throw MacCommercialRuntimeError.invalidDeviceIdentity
        }
        let installationID = random.scBase64URL
        let record = MacCommercialRuntimeInstallationRecord(
            installationID: installationID,
            publicKeyThumbprint: thumbprint
        )
        let data = try JSONEncoder().encode(record)
        var query = baseQuery()
        query[kSecValueData as String] = data
        query[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(query as CFDictionary, nil)
        if status == errSecDuplicateItem {
            let update = SecItemUpdate(
                baseQuery() as CFDictionary,
                [kSecValueData as String: data] as CFDictionary
            )
            guard update == errSecSuccess else {
                throw MacCommercialRuntimeError.invalidDeviceIdentity
            }
        } else if status != errSecSuccess {
            throw MacCommercialRuntimeError.invalidDeviceIdentity
        }
        return installationID
    }

    private func load() -> MacCommercialRuntimeInstallationRecord? {
        var query = baseQuery()
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return try? JSONDecoder().decode(MacCommercialRuntimeInstallationRecord.self, from: data)
    }

    private func baseQuery() -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecUseDataProtectionKeychain as String: true,
        ]
    }

    private static func validInstallationID(_ value: String) -> Bool {
        value.utf8.count >= 43 && value.utf8.count <= 128
    }
}

extension Data {
    var scBase64URL: String {
        base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}
