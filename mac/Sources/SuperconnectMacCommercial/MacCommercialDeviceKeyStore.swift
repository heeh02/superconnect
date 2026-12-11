import CryptoKit
import Foundation
import Security

public struct MacCommercialDeviceIdentity: Equatable, Sendable {
    public let publicKeySEC1: Data
    public let thumbprintSHA256: Data
}

public enum MacCommercialDeviceKeyError: Error, Equatable {
    case unavailable(OSStatus)
    case malformedPublicKey
    case signingFailed
}

protocol MacCommercialDeviceKeyProviding: AnyObject {
    func loadOrCreate() throws -> MacCommercialDeviceIdentity
    func sign(_ challenge: Data) throws -> Data
}

public final class MacCommercialDeviceKeyStore: MacCommercialDeviceKeyProviding {
    private let applicationTag: Data

    public init(applicationTag: String = "com.superconnect.commercial.device-signing.v1") {
        self.applicationTag = Data(applicationTag.utf8)
    }

    public func loadOrCreate() throws -> MacCommercialDeviceIdentity {
        let privateKey: SecKey
        if let existing = loadPrivateKey() {
            privateKey = existing
        } else {
            privateKey = try createPrivateKey()
        }
        return try identity(privateKey: privateKey)
    }

    public func sign(_ challenge: Data) throws -> Data {
        let privateKey = try loadPrivateKey() ?? createPrivateKey()
        var error: Unmanaged<CFError>?
        guard SecKeyIsAlgorithmSupported(
            privateKey, .sign, .ecdsaSignatureMessageX962SHA256
        ), let signature = SecKeyCreateSignature(
            privateKey,
            .ecdsaSignatureMessageX962SHA256,
            challenge as CFData,
            &error
        ) as Data? else {
            throw MacCommercialDeviceKeyError.signingFailed
        }
        return signature
    }

    private func loadPrivateKey() -> SecKey? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassKey,
            kSecAttrApplicationTag as String: applicationTag,
            kSecAttrKeyType as String: kSecAttrKeyTypeECSECPrimeRandom,
            kSecReturnRef as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
            kSecUseDataProtectionKeychain as String: true,
        ]
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let result,
              CFGetTypeID(result) == SecKeyGetTypeID() else {
            return nil
        }
        return (result as! SecKey)
    }

    private func createPrivateKey() throws -> SecKey {
        let attributes: [String: Any] = [
            kSecAttrKeyType as String: kSecAttrKeyTypeECSECPrimeRandom,
            kSecAttrKeySizeInBits as String: 256,
            kSecUseDataProtectionKeychain as String: true,
            kSecPrivateKeyAttrs as String: [
                kSecAttrIsPermanent as String: true,
                kSecAttrApplicationTag as String: applicationTag,
                kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
            ],
        ]
        var error: Unmanaged<CFError>?
        if let key = SecKeyCreateRandomKey(attributes as CFDictionary, &error) {
            return key
        }
        if let winner = loadPrivateKey() { return winner }
        let status = error.map { OSStatus(CFErrorGetCode($0.takeRetainedValue())) }
            ?? errSecNotAvailable
        throw MacCommercialDeviceKeyError.unavailable(status)
    }

    private func identity(privateKey: SecKey) throws -> MacCommercialDeviceIdentity {
        guard let publicKey = SecKeyCopyPublicKey(privateKey) else {
            throw MacCommercialDeviceKeyError.malformedPublicKey
        }
        var error: Unmanaged<CFError>?
        guard let bytes = SecKeyCopyExternalRepresentation(publicKey, &error) as Data?,
              bytes.count == 65,
              bytes.first == 0x04 else {
            throw MacCommercialDeviceKeyError.malformedPublicKey
        }
        return MacCommercialDeviceIdentity(
            publicKeySEC1: bytes,
            thumbprintSHA256: Data(SHA256.hash(data: bytes))
        )
    }
}
