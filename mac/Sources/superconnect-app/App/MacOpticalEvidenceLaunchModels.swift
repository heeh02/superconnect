import CryptoKit
import Darwin
import Foundation

enum MacOpticalEvidenceLaunchError: Error, Equatable, CustomStringConvertible {
    case invalidArguments
    case pathNotAbsolute
    case pathNotCanonical
    case symlinkRejected
    case notRegularFile
    case hardlinkRejected
    case invalidFileMode(UInt16)
    case ownerMismatch
    case privateParentRequired
    case fileChangedDuringRead
    case fileTooLarge
    case invalidJSON
    case duplicateJSONKey(String)
    case unknownJSONKey(String)
    case missingJSONKey(String)
    case invalidContract
    case invalidField(String)
    case dirtyBuildRejected
    case sourceMismatch
    case bundleMismatch
    case executableMismatch
    case expired
    case alreadyConsumed
    case receiptCreateFailed(Int32)
    case receiptWriteFailed(Int32)
    case processIdentityUnavailable

    var description: String {
        switch self {
        case .invalidArguments: return "invalid optical evidence launch arguments"
        case .pathNotAbsolute: return "optical evidence config path must be absolute"
        case .pathNotCanonical: return "optical evidence config path must be lexically canonical"
        case .symlinkRejected: return "optical evidence config symlink is forbidden"
        case .notRegularFile: return "optical evidence config must be a regular file"
        case .hardlinkRejected: return "optical evidence config hard link is forbidden"
        case .invalidFileMode(let mode): return "optical evidence config mode must be 0600, got \(mode)"
        case .ownerMismatch: return "optical evidence config owner does not match process euid"
        case .privateParentRequired: return "optical evidence config parent must be same-owner mode 0700"
        case .fileChangedDuringRead: return "optical evidence config changed while being claimed"
        case .fileTooLarge: return "optical evidence config exceeds the bounded size"
        case .invalidJSON: return "optical evidence config is not strict flat JSON"
        case .duplicateJSONKey(let key): return "duplicate optical evidence config key: \(key)"
        case .unknownJSONKey(let key): return "unknown optical evidence config key: \(key)"
        case .missingJSONKey(let key): return "missing optical evidence config key: \(key)"
        case .invalidContract: return "wrong optical evidence launch contract"
        case .invalidField(let field): return "invalid optical evidence config field: \(field)"
        case .dirtyBuildRejected: return "dirty or unidentified build cannot run optical evidence"
        case .sourceMismatch: return "optical evidence source SHA does not match this app"
        case .bundleMismatch: return "optical evidence bundle identifier does not match this app"
        case .executableMismatch: return "optical evidence executable hash does not match this app"
        case .expired: return "optical evidence launch contract has expired"
        case .alreadyConsumed: return "optical evidence launch contract was already consumed"
        case .receiptCreateFailed(let code): return "optical evidence receipt create failed: \(code)"
        case .receiptWriteFailed(let code): return "optical evidence receipt write failed: \(code)"
        case .processIdentityUnavailable: return "formal app process identity is unavailable"
        }
    }
}

struct MacOpticalEvidenceProcessIdentity: Equatable {
    let sourceSHA: String
    let bundleIdentifier: String
    let executableSHA256: String
    let buildIsDirty: Bool
    let effectiveUID: uid_t

    static func current(bundle: Bundle = .main) throws -> Self {
        guard let info = bundle.infoDictionary,
              let sourceSHA = info["SuperconnectBuildGitCommit"] as? String,
              let buildIsDirty = info["SuperconnectBuildGitDirty"] as? Bool,
              let bundleIdentifier = bundle.bundleIdentifier,
              let executable = bundle.executableURL else {
            throw MacOpticalEvidenceLaunchError.processIdentityUnavailable
        }
        return Self(
            sourceSHA: sourceSHA,
            bundleIdentifier: bundleIdentifier,
            executableSHA256: try MacOpticalEvidenceDomainHash.fileSHA256(executable),
            buildIsDirty: buildIsDirty,
            effectiveUID: geteuid()
        )
    }
}

struct MacOpticalEvidenceLaunchContract: Equatable {
    static let name = "superconnect.mac-optical-evidence-launch.v1"

    let sourceSHA: String
    let bundleIdentifier: String
    let executableSHA256: String
    let sessionIDHashHex: String
    let receiverGeneration: UInt64
    let expectedPeerIdentityHashHex: String
    let expectedHostConnectionGeneration: Int
    let expiresAtUnixSeconds: UInt64

    func validate(claimedAt: UInt64) throws {
        guard MacOpticalEvidenceDomainHash.isLowerHex(sourceSHA, count: 40) else {
            throw MacOpticalEvidenceLaunchError.invalidField("sourceSha")
        }
        guard !bundleIdentifier.isEmpty,
              bundleIdentifier.utf8.count <= 255,
              bundleIdentifier.utf8.allSatisfy({ $0 >= 0x21 && $0 <= 0x7e }) else {
            throw MacOpticalEvidenceLaunchError.invalidField("bundleIdentifier")
        }
        for (name, value) in [
            ("executableSha256", executableSHA256),
            ("sessionIdSha256", sessionIDHashHex),
            ("expectedPeerIdentityHashSha256", expectedPeerIdentityHashHex),
        ] where !MacOpticalEvidenceDomainHash.isLowerHex(value, count: 64) {
            throw MacOpticalEvidenceLaunchError.invalidField(name)
        }
        guard expectedHostConnectionGeneration > 0 else {
            throw MacOpticalEvidenceLaunchError.invalidField("expectedHostConnectionGeneration")
        }
        guard receiverGeneration > 0 else {
            throw MacOpticalEvidenceLaunchError.invalidField("receiverGeneration")
        }
        guard expiresAtUnixSeconds > claimedAt else {
            throw MacOpticalEvidenceLaunchError.expired
        }
        guard expiresAtUnixSeconds - claimedAt <= 600 else {
            throw MacOpticalEvidenceLaunchError.invalidField("expiresAtUnixSeconds")
        }
    }
}

struct MacOpticalEvidenceLaunchGrant: Equatable {
    let contract: MacOpticalEvidenceLaunchContract
    let bindingHashHex: String
    let claimedAtUnixSeconds: UInt64

    init(
        contract: MacOpticalEvidenceLaunchContract,
        bindingHashHex: String,
        claimedAtUnixSeconds: UInt64
    ) throws {
        try contract.validate(claimedAt: claimedAtUnixSeconds)
        guard MacOpticalEvidenceDomainHash.isLowerHex(bindingHashHex, count: 64) else {
            throw MacOpticalEvidenceLaunchError.invalidField("bindingSha256")
        }
        self.contract = contract
        self.bindingHashHex = bindingHashHex
        self.claimedAtUnixSeconds = claimedAtUnixSeconds
    }
}

enum MacOpticalEvidenceDomainHash {
    private static func hash(domain: String, parts: [Data]) -> String {
        var hasher = SHA256()
        hasher.update(data: Data(domain.utf8))
        hasher.update(data: Data([0]))
        for part in parts {
            var length = UInt64(part.count).bigEndian
            withUnsafeBytes(of: &length) { hasher.update(data: Data($0)) }
            hasher.update(data: part)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    static func peerIdentity(_ rawIdentity: String) -> String {
        hash(domain: "superconnect.mac-optical-peer-identity.v1", parts: [Data(rawIdentity.utf8)])
    }

    static func launchBinding(_ contract: MacOpticalEvidenceLaunchContract) -> String {
        var receiverGeneration = contract.receiverGeneration.bigEndian
        var hostGeneration = UInt64(contract.expectedHostConnectionGeneration).bigEndian
        var expiration = contract.expiresAtUnixSeconds.bigEndian
        return hash(domain: "superconnect.mac-optical-launch-binding.v1", parts: [
            Data(contract.sourceSHA.utf8), Data(contract.bundleIdentifier.utf8),
            Data(contract.executableSHA256.utf8), Data(contract.sessionIDHashHex.utf8),
            Data(bytes: &receiverGeneration, count: MemoryLayout<UInt64>.size),
            Data(contract.expectedPeerIdentityHashHex.utf8),
            Data(bytes: &hostGeneration, count: MemoryLayout<UInt64>.size),
            Data(bytes: &expiration, count: MemoryLayout<UInt64>.size),
        ])
    }

    static func fileSHA256(_ url: URL) throws -> String {
        let descriptor = open(url.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
        guard descriptor >= 0 else {
            throw MacOpticalEvidenceLaunchError.processIdentityUnavailable
        }
        defer { close(descriptor) }
        var before = stat()
        guard fstat(descriptor, &before) == 0, (before.st_mode & S_IFMT) == S_IFREG else {
            throw MacOpticalEvidenceLaunchError.processIdentityUnavailable
        }
        var hasher = SHA256()
        var buffer = [UInt8](repeating: 0, count: 1 << 20)
        while true {
            let count = read(descriptor, &buffer, buffer.count)
            if count < 0, errno == EINTR { continue }
            guard count >= 0 else { throw MacOpticalEvidenceLaunchError.processIdentityUnavailable }
            if count == 0 { break }
            hasher.update(data: Data(buffer[0..<count]))
        }
        var after = stat()
        guard fstat(descriptor, &after) == 0,
              before.st_dev == after.st_dev, before.st_ino == after.st_ino,
              before.st_size == after.st_size, before.st_mtimespec.tv_sec == after.st_mtimespec.tv_sec,
              before.st_mtimespec.tv_nsec == after.st_mtimespec.tv_nsec,
              before.st_ctimespec.tv_sec == after.st_ctimespec.tv_sec,
              before.st_ctimespec.tv_nsec == after.st_ctimespec.tv_nsec else {
            throw MacOpticalEvidenceLaunchError.processIdentityUnavailable
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    static func isLowerHex(_ value: String, count: Int) -> Bool {
        value.utf8.count == count && value.utf8.allSatisfy {
            (0x30...0x39).contains($0) || (0x61...0x66).contains($0)
        }
    }
}

enum MacOpticalEvidenceLaunchResolution {
    case ordinary
    case evidence(MacOpticalEvidenceLaunchGrant)

    var isOrdinary: Bool {
        if case .ordinary = self { return true }
        return false
    }

    var evidenceGrant: MacOpticalEvidenceLaunchGrant? {
        guard case .evidence(let grant) = self else { return nil }
        return grant
    }
}

enum MacOpticalEvidenceLaunchEntry {
    static let flag = "--superconnect-optical-evidence-config-v1"
    private static let reservedPrefix = "--superconnect-optical-evidence"

    static func resolve(
        arguments: [String] = CommandLine.arguments,
        load: (String) throws -> MacOpticalEvidenceLaunchGrant
    ) throws -> MacOpticalEvidenceLaunchResolution {
        let reserved = arguments.dropFirst().filter { $0.contains(reservedPrefix) }
        guard !reserved.isEmpty else { return .ordinary }
        guard arguments.count == 3, arguments[1] == flag else {
            throw MacOpticalEvidenceLaunchError.invalidArguments
        }
        return .evidence(try load(arguments[2]))
    }
}
