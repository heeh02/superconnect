import CryptoKit
import Foundation
import Security

struct IPadCommercialDeviceIdentity: Equatable, Sendable {
    let publicKeySEC1: Data
    let thumbprintSHA256: Data
}

enum IPadCommercialDeviceKeyError: Error, Equatable {
    case unavailable(OSStatus)
    case malformedPublicKey
    case signingFailed
}

protocol IPadCommercialDeviceKeyProviding: AnyObject {
    func loadOrCreate() throws -> IPadCommercialDeviceIdentity
    func sign(_ challenge: Data) throws -> Data
}

final class IPadCommercialDeviceKeyStore: IPadCommercialDeviceKeyProviding {
    private let applicationTag = Data("com.superconnect.ipad.device-signing.v1".utf8)

    func loadOrCreate() throws -> IPadCommercialDeviceIdentity {
        let privateKey = try loadPrivateKey() ?? createPrivateKey()
        return try identity(privateKey: privateKey)
    }

    func sign(_ challenge: Data) throws -> Data {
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
            throw IPadCommercialDeviceKeyError.signingFailed
        }
        return signature
    }

    private func loadPrivateKey() throws -> SecKey? {
        var result: CFTypeRef?
        let status = SecItemCopyMatching(baseQuery(returnReference: true) as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let result,
              CFGetTypeID(result) == SecKeyGetTypeID() else {
            throw IPadCommercialDeviceKeyError.unavailable(status)
        }
        return (result as! SecKey)
    }

    private func createPrivateKey() throws -> SecKey {
        let attributes: [String: Any] = [
            kSecAttrKeyType as String: kSecAttrKeyTypeECSECPrimeRandom,
            kSecAttrKeySizeInBits as String: 256,
            kSecPrivateKeyAttrs as String: [
                kSecAttrIsPermanent as String: true,
                kSecAttrApplicationTag as String: applicationTag,
                kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
            ],
        ]
        var error: Unmanaged<CFError>?
        if let key = SecKeyCreateRandomKey(attributes as CFDictionary, &error) { return key }
        if let winner = try loadPrivateKey() { return winner }
        let status = error.map { OSStatus(CFErrorGetCode($0.takeRetainedValue())) }
            ?? errSecNotAvailable
        throw IPadCommercialDeviceKeyError.unavailable(status)
    }

    private func identity(privateKey: SecKey) throws -> IPadCommercialDeviceIdentity {
        guard let publicKey = SecKeyCopyPublicKey(privateKey) else {
            throw IPadCommercialDeviceKeyError.malformedPublicKey
        }
        var error: Unmanaged<CFError>?
        guard let bytes = SecKeyCopyExternalRepresentation(publicKey, &error) as Data?,
              bytes.count == 65, bytes.first == 0x04 else {
            throw IPadCommercialDeviceKeyError.malformedPublicKey
        }
        return IPadCommercialDeviceIdentity(
            publicKeySEC1: bytes,
            thumbprintSHA256: Data(SHA256.hash(data: bytes))
        )
    }

    private func baseQuery(returnReference: Bool) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassKey,
            kSecAttrApplicationTag as String: applicationTag,
            kSecAttrKeyType as String: kSecAttrKeyTypeECSECPrimeRandom,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        if returnReference { query[kSecReturnRef as String] = true }
        return query
    }
}
