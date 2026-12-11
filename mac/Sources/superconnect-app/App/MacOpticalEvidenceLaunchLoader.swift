import Darwin
import Foundation

private enum MacOpticalEvidenceJSONScalar: Equatable {
    case string(String)
    case unsigned(UInt64)
}

private struct MacOpticalEvidenceStrictJSON {
    private let bytes: [UInt8]
    private var index = 0

    init(data: Data) { bytes = Array(data) }

    mutating func decode() throws -> [String: MacOpticalEvidenceJSONScalar] {
        skipWhitespace()
        guard consume(0x7b) else { throw MacOpticalEvidenceLaunchError.invalidJSON }
        skipWhitespace()
        var values: [String: MacOpticalEvidenceJSONScalar] = [:]
        if consume(0x7d) {
            skipWhitespace()
            guard index == bytes.count else { throw MacOpticalEvidenceLaunchError.invalidJSON }
            return values
        }
        while true {
            let key = try parseString()
            guard values[key] == nil else {
                throw MacOpticalEvidenceLaunchError.duplicateJSONKey(key)
            }
            skipWhitespace()
            guard consume(0x3a) else { throw MacOpticalEvidenceLaunchError.invalidJSON }
            skipWhitespace()
            values[key] = try parseScalar()
            skipWhitespace()
            if consume(0x7d) { break }
            guard consume(0x2c) else { throw MacOpticalEvidenceLaunchError.invalidJSON }
            skipWhitespace()
        }
        skipWhitespace()
        guard index == bytes.count else { throw MacOpticalEvidenceLaunchError.invalidJSON }
        return values
    }

    private mutating func parseScalar() throws -> MacOpticalEvidenceJSONScalar {
        guard index < bytes.count else { throw MacOpticalEvidenceLaunchError.invalidJSON }
        if bytes[index] == 0x22 { return .string(try parseString()) }
        return .unsigned(try parseUnsigned())
    }

    private mutating func parseUnsigned() throws -> UInt64 {
        let start = index
        while index < bytes.count, (0x30...0x39).contains(bytes[index]) { index += 1 }
        guard index > start else { throw MacOpticalEvidenceLaunchError.invalidJSON }
        let digits = bytes[start..<index]
        guard digits.count == 1 || digits.first != 0x30,
              let value = UInt64(String(decoding: digits, as: UTF8.self)) else {
            throw MacOpticalEvidenceLaunchError.invalidJSON
        }
        return value
    }

    private mutating func parseString() throws -> String {
        guard index < bytes.count, bytes[index] == 0x22 else {
            throw MacOpticalEvidenceLaunchError.invalidJSON
        }
        let start = index
        index += 1
        var escaped = false
        while index < bytes.count {
            let byte = bytes[index]
            index += 1
            if escaped { escaped = false; continue }
            if byte == 0x5c { escaped = true; continue }
            if byte == 0x22 {
                let token = Data(bytes[start..<index])
                let wrapped = Data([0x5b]) + token + Data([0x5d])
                guard let array = try? JSONSerialization.jsonObject(with: wrapped) as? [Any],
                      array.count == 1, let string = array[0] as? String else {
                    throw MacOpticalEvidenceLaunchError.invalidJSON
                }
                return string
            }
            guard byte >= 0x20 else { throw MacOpticalEvidenceLaunchError.invalidJSON }
        }
        throw MacOpticalEvidenceLaunchError.invalidJSON
    }

    private mutating func skipWhitespace() {
        while index < bytes.count, [0x20, 0x09, 0x0a, 0x0d].contains(bytes[index]) { index += 1 }
    }

    private mutating func consume(_ byte: UInt8) -> Bool {
        guard index < bytes.count, bytes[index] == byte else { return false }
        index += 1
        return true
    }
}

struct MacOpticalEvidenceLaunchLoader {
    private static let maximumConfigBytes = 16 * 1024
    private static let allowedKeys: Set<String> = [
        "contract", "sourceSha", "bundleIdentifier", "executableSha256",
        "sessionIdSha256", "receiverGeneration", "expectedPeerIdentityHashSha256",
        "expectedHostConnectionGeneration", "expiresAtUnixSeconds",
    ]

    let identity: MacOpticalEvidenceProcessIdentity
    let nowUnixSeconds: () -> UInt64

    static func receiptURL(for configURL: URL) -> URL {
        URL(fileURLWithPath: configURL.path + ".superconnect-consumed-v1")
    }

    func load(path: String) throws -> MacOpticalEvidenceLaunchGrant {
        guard path.hasPrefix("/") else { throw MacOpticalEvidenceLaunchError.pathNotAbsolute }
        let lexicalComponents = path.split(separator: "/", omittingEmptySubsequences: true)
        guard !lexicalComponents.isEmpty,
              lexicalComponents.allSatisfy({ $0 != "." && $0 != ".." }),
              "/" + lexicalComponents.joined(separator: "/") == path else {
            throw MacOpticalEvidenceLaunchError.pathNotCanonical
        }
        guard !identity.buildIsDirty else { throw MacOpticalEvidenceLaunchError.dirtyBuildRejected }
        let parent = try openSecureParent(path)
        defer { close(parent.descriptor) }
        let descriptor = openat(
            parent.descriptor, parent.configName, O_RDONLY | O_CLOEXEC | O_NOFOLLOW
        )
        guard descriptor >= 0 else {
            if errno == ELOOP { throw MacOpticalEvidenceLaunchError.symlinkRejected }
            throw MacOpticalEvidenceLaunchError.notRegularFile
        }
        defer { close(descriptor) }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
            throw MacOpticalEvidenceLaunchError.fileChangedDuringRead
        }
        defer { flock(descriptor, LOCK_UN) }
        let openedStat = try secureConfigDescriptorStat(descriptor)
        let data = try readBounded(descriptor)
        let claimedAt = nowUnixSeconds()
        let contract = try decodeContract(data, claimedAt: claimedAt)
        try verifyProcessBinding(contract)
        guard try readBounded(descriptor) == data,
              sameFile(try secureConfigDescriptorStat(descriptor), openedStat),
              sameDirectory(try descriptorStat(parent.descriptor), parent.status) else {
            throw MacOpticalEvidenceLaunchError.fileChangedDuringRead
        }
        let bindingHash = MacOpticalEvidenceDomainHash.launchBinding(contract)
        let grant = try MacOpticalEvidenceLaunchGrant(
            contract: contract,
            bindingHashHex: bindingHash,
            claimedAtUnixSeconds: claimedAt
        )
        try createConsumeReceipt(
            parentDescriptor: parent.descriptor,
            name: parent.configName + ".superconnect-consumed-v1",
            bindingHash: bindingHash,
            claimedAt: claimedAt
        )
        // The receipt is now a permanent crash-safe poison. If bytes changed across the claim,
        // reject this process too; a future process still cannot reuse the identity.
        guard try readBounded(descriptor) == data,
              sameFile(try secureConfigDescriptorStat(descriptor), openedStat),
              sameDirectory(try descriptorStat(parent.descriptor), parent.status) else {
            throw MacOpticalEvidenceLaunchError.fileChangedDuringRead
        }
        return grant
    }

    private struct SecureParent {
        let descriptor: Int32
        let configName: String
        let status: stat
    }

    private func openSecureParent(_ path: String) throws -> SecureParent {
        let components = path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        guard components.count >= 2, let configName = components.last,
              configName != ".", configName != ".." else {
            throw MacOpticalEvidenceLaunchError.pathNotCanonical
        }
        var current = open("/", O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
        guard current >= 0 else { throw MacOpticalEvidenceLaunchError.privateParentRequired }
        for component in components.dropLast() {
            let next = openat(
                current, component, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW
            )
            let failure = errno
            close(current)
            guard next >= 0 else {
                if failure == ELOOP || failure == ENOTDIR {
                    throw MacOpticalEvidenceLaunchError.symlinkRejected
                }
                throw MacOpticalEvidenceLaunchError.privateParentRequired
            }
            current = next
        }
        do {
            let value = try descriptorStat(current)
            guard (value.st_mode & S_IFMT) == S_IFDIR,
                  (value.st_mode & 0o777) == 0o700 else {
                throw MacOpticalEvidenceLaunchError.privateParentRequired
            }
            guard value.st_uid == identity.effectiveUID else {
                throw MacOpticalEvidenceLaunchError.ownerMismatch
            }
            return SecureParent(descriptor: current, configName: configName, status: value)
        } catch {
            close(current)
            throw error
        }
    }

    private func secureConfigDescriptorStat(_ descriptor: Int32) throws -> stat {
        let value = try descriptorStat(descriptor)
        guard (value.st_mode & S_IFMT) == S_IFREG else {
            throw MacOpticalEvidenceLaunchError.notRegularFile
        }
        let mode = UInt16(value.st_mode & 0o777)
        guard mode == 0o600 else { throw MacOpticalEvidenceLaunchError.invalidFileMode(mode) }
        guard value.st_uid == identity.effectiveUID else {
            throw MacOpticalEvidenceLaunchError.ownerMismatch
        }
        guard value.st_size > 0, value.st_size <= Self.maximumConfigBytes else {
            throw MacOpticalEvidenceLaunchError.fileTooLarge
        }
        guard value.st_nlink == 1 else { throw MacOpticalEvidenceLaunchError.hardlinkRejected }
        return value
    }

    private func descriptorStat(_ descriptor: Int32) throws -> stat {
        var value = stat()
        guard fstat(descriptor, &value) == 0 else {
            throw MacOpticalEvidenceLaunchError.fileChangedDuringRead
        }
        return value
    }

    private func sameFile(_ left: stat, _ right: stat) -> Bool {
        left.st_dev == right.st_dev && left.st_ino == right.st_ino
            && left.st_uid == right.st_uid && left.st_mode == right.st_mode
            && left.st_size == right.st_size && left.st_nlink == right.st_nlink
            && left.st_mtimespec.tv_sec == right.st_mtimespec.tv_sec
            && left.st_mtimespec.tv_nsec == right.st_mtimespec.tv_nsec
            && left.st_ctimespec.tv_sec == right.st_ctimespec.tv_sec
            && left.st_ctimespec.tv_nsec == right.st_ctimespec.tv_nsec
    }

    private func sameDirectory(_ left: stat, _ right: stat) -> Bool {
        left.st_dev == right.st_dev && left.st_ino == right.st_ino
            && left.st_uid == right.st_uid && left.st_mode == right.st_mode
    }

    private func readBounded(_ descriptor: Int32) throws -> Data {
        guard lseek(descriptor, 0, SEEK_SET) == 0 else {
            throw MacOpticalEvidenceLaunchError.fileChangedDuringRead
        }
        var output = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let count = read(descriptor, &buffer, buffer.count)
            if count < 0, errno == EINTR { continue }
            guard count >= 0 else { throw MacOpticalEvidenceLaunchError.fileChangedDuringRead }
            if count == 0 { break }
            output.append(contentsOf: buffer[0..<count])
            guard output.count <= Self.maximumConfigBytes else {
                throw MacOpticalEvidenceLaunchError.fileTooLarge
            }
        }
        return output
    }

    private func decodeContract(_ data: Data, claimedAt: UInt64) throws
        -> MacOpticalEvidenceLaunchContract {
        var parser = MacOpticalEvidenceStrictJSON(data: data)
        let values = try parser.decode()
        if let unknown = values.keys.first(where: { !Self.allowedKeys.contains($0) }) {
            throw MacOpticalEvidenceLaunchError.unknownJSONKey(unknown)
        }
        for key in Self.allowedKeys where values[key] == nil {
            throw MacOpticalEvidenceLaunchError.missingJSONKey(key)
        }
        func string(_ key: String) throws -> String {
            guard case .string(let value) = values[key] else {
                throw MacOpticalEvidenceLaunchError.invalidJSON
            }
            return value
        }
        func unsigned(_ key: String) throws -> UInt64 {
            guard case .unsigned(let value) = values[key] else {
                throw MacOpticalEvidenceLaunchError.invalidJSON
            }
            return value
        }
        guard try string("contract") == MacOpticalEvidenceLaunchContract.name else {
            throw MacOpticalEvidenceLaunchError.invalidContract
        }
        let rawGeneration = try unsigned("expectedHostConnectionGeneration")
        guard let generation = Int(exactly: rawGeneration) else {
            throw MacOpticalEvidenceLaunchError.invalidField("expectedHostConnectionGeneration")
        }
        let contract = MacOpticalEvidenceLaunchContract(
            sourceSHA: try string("sourceSha"),
            bundleIdentifier: try string("bundleIdentifier"),
            executableSHA256: try string("executableSha256"),
            sessionIDHashHex: try string("sessionIdSha256"),
            receiverGeneration: try unsigned("receiverGeneration"),
            expectedPeerIdentityHashHex: try string("expectedPeerIdentityHashSha256"),
            expectedHostConnectionGeneration: generation,
            expiresAtUnixSeconds: try unsigned("expiresAtUnixSeconds")
        )
        try contract.validate(claimedAt: claimedAt)
        return contract
    }

    private func verifyProcessBinding(_ contract: MacOpticalEvidenceLaunchContract) throws {
        guard contract.sourceSHA == identity.sourceSHA else {
            throw MacOpticalEvidenceLaunchError.sourceMismatch
        }
        guard contract.bundleIdentifier == identity.bundleIdentifier else {
            throw MacOpticalEvidenceLaunchError.bundleMismatch
        }
        guard contract.executableSHA256 == identity.executableSHA256 else {
            throw MacOpticalEvidenceLaunchError.executableMismatch
        }
    }

    private func createConsumeReceipt(
        parentDescriptor: Int32,
        name: String,
        bindingHash: String,
        claimedAt: UInt64
    ) throws {
        let descriptor = openat(
            parentDescriptor,
            name,
            O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW,
            mode_t(0o600)
        )
        guard descriptor >= 0 else {
            if errno == EEXIST || errno == ELOOP {
                throw MacOpticalEvidenceLaunchError.alreadyConsumed
            }
            throw MacOpticalEvidenceLaunchError.receiptCreateFailed(errno)
        }
        // Persist the empty poison entry first. Any later failure remains permanently consumed.
        guard fsync(parentDescriptor) == 0 else {
            let failure = errno
            close(descriptor)
            throw MacOpticalEvidenceLaunchError.receiptWriteFailed(failure)
        }
        guard fchmod(descriptor, mode_t(0o600)) == 0 else {
            let failure = errno
            close(descriptor)
            throw MacOpticalEvidenceLaunchError.receiptWriteFailed(failure)
        }
        let receipt = Data(
            "{\"bindingSha256\":\"\(bindingHash)\",\"claimedAtUnixSeconds\":\(claimedAt),"
                .appending("\"classification\":\"CONSUMED_NOT_HANDSHAKED_NOT_PRESENTATION_EVIDENCE\",")
                .appending("\"contract\":\"superconnect.mac-optical-evidence-consume.v1\"}\n").utf8
        )
        var offset = 0
        let result = receipt.withUnsafeBytes { raw -> Int32 in
            guard let base = raw.baseAddress else { return 0 }
            while offset < raw.count {
                let count = write(descriptor, base.advanced(by: offset), raw.count - offset)
                if count < 0, errno == EINTR { continue }
                if count <= 0 { return errno }
                offset += count
            }
            if fcntl(descriptor, F_FULLFSYNC) == 0 { return 0 }
            return fsync(descriptor) == 0 ? 0 : errno
        }
        if result == 0 {
            var status = stat()
            if fstat(descriptor, &status) != 0 || (status.st_mode & S_IFMT) != S_IFREG
                || (status.st_mode & 0o777) != 0o600 || status.st_uid != identity.effectiveUID
                || status.st_nlink != 1 {
                let failure = errno == 0 ? EIO : errno
                close(descriptor)
                _ = fsync(parentDescriptor)
                throw MacOpticalEvidenceLaunchError.receiptWriteFailed(failure)
            }
        }
        let closeResult = close(descriptor)
        let closeFailure = closeResult == 0 ? 0 : errno
        let parentSyncResult = fsync(parentDescriptor)
        let parentSyncFailure = parentSyncResult == 0 ? 0 : errno
        guard result == 0, closeResult == 0, parentSyncResult == 0 else {
            throw MacOpticalEvidenceLaunchError.receiptWriteFailed(
                result != 0 ? result : (closeFailure != 0 ? closeFailure
                    : (parentSyncFailure == 0 ? EIO : parentSyncFailure))
            )
        }
    }
}
