import Foundation
import SuperconnectCore

/// Typed failures contain lengths only; generated secret material is never included in diagnostics.
public enum MacPrivateResponderSystemEntropyError: Error, Equatable, Sendable {
    case invalidRequestedByteCount(Int)
    case unexpectedByteCount(expected: Int, actual: Int)
    case unexpectedPrivateScalarByteCount(actual: Int)
}

/// Production entropy boundary for the private responder.
///
/// Randomness and valid P-256 scalar creation remain platform effects. Deterministic proof, ECDH,
/// HKDF and AEAD operations continue to execute through the Rust-backed Core adapter.
public final class MacPrivateResponderSystemEntropy:
    MacPrivateResponderEntropyProviding {
    private let randomBytesProvider: (Int) -> Data
    private let ephemeralPrivateScalarProvider: () -> Data

    public convenience init() {
        self.init(
            randomBytes: AuthCrypto.randomBytes,
            ephemeralPrivateScalar: AuthCrypto.newEphemeralPrivateScalar
        )
    }

    init(
        randomBytes: @escaping (Int) -> Data,
        ephemeralPrivateScalar: @escaping () -> Data
    ) {
        randomBytesProvider = randomBytes
        ephemeralPrivateScalarProvider = ephemeralPrivateScalar
    }

    public func randomBytes(count: Int) throws -> Data {
        guard count > 0 else {
            throw MacPrivateResponderSystemEntropyError.invalidRequestedByteCount(count)
        }
        let value = randomBytesProvider(count)
        guard value.count == count else {
            throw MacPrivateResponderSystemEntropyError.unexpectedByteCount(
                expected: count,
                actual: value.count
            )
        }
        return value
    }

    public func ephemeralP256PrivateScalar() throws -> Data {
        let value = ephemeralPrivateScalarProvider()
        guard value.count == 32 else {
            throw MacPrivateResponderSystemEntropyError.unexpectedPrivateScalarByteCount(
                actual: value.count
            )
        }
        return value
    }
}
