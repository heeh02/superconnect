import Darwin
import Foundation
import XCTest
@testable import superconnect_app_standard

final class MacOpticalEvidenceLaunchEntryTests: XCTestCase {
    private let now: UInt64 = 1_800_000_000
    private let sourceSHA = String(repeating: "1", count: 40)
    private let executableSHA = String(repeating: "2", count: 64)
    private let sessionHash = String(repeating: "3", count: 64)
    private let peerHash = String(repeating: "4", count: 64)
    private let bundleID = "com.superconnect.standard"

    func testOrdinaryLaunchDoesNotConsultConfigLoader() throws {
        var loads = 0
        let resolution = try MacOpticalEvidenceLaunchEntry.resolve(
            arguments: ["/Applications/Superconnect.app/Contents/MacOS/superconnect"],
            load: { _ in loads += 1; throw ProbeError.unexpectedLoad }
        )
        XCTAssertTrue(resolution.isOrdinary)
        XCTAssertEqual(loads, 0)

        let ordinaryWithSystemArgument = try MacOpticalEvidenceLaunchEntry.resolve(
            arguments: ["superconnect", "-ApplePersistenceIgnoreState", "YES"],
            load: { _ in loads += 1; throw ProbeError.unexpectedLoad }
        )
        XCTAssertTrue(ordinaryWithSystemArgument.isOrdinary)
        XCTAssertEqual(loads, 0)
    }

    func testExactQAFlagLoadsOnceAndMalformedVariantsFailClosed() throws {
        let grant = try fixtureGrant()
        var paths: [String] = []
        let result = try MacOpticalEvidenceLaunchEntry.resolve(
            arguments: ["superconnect", MacOpticalEvidenceLaunchEntry.flag, "/private/tmp/config.json"],
            load: { path in paths.append(path); return grant }
        )
        XCTAssertEqual(paths, ["/private/tmp/config.json"])
        XCTAssertNotNil(result.evidenceGrant)

        for arguments in [
            ["superconnect", MacOpticalEvidenceLaunchEntry.flag],
            ["superconnect", MacOpticalEvidenceLaunchEntry.flag, "/a", "extra"],
            ["superconnect", "--superconnect-optical-evidence-config-v2", "/a"],
            ["superconnect", "prefix" + MacOpticalEvidenceLaunchEntry.flag, "/a"],
        ] {
            XCTAssertThrowsError(
                try MacOpticalEvidenceLaunchEntry.resolve(arguments: arguments) { _ in grant }
            ) { error in
                XCTAssertEqual(error as? MacOpticalEvidenceLaunchError, .invalidArguments)
            }
        }
    }

    func testValidSecureConfigCreatesSanitizedAdjacentConsumeReceipt() throws {
        try withFixture { fixture in
            let grant = try fixture.loader.load(path: fixture.config.path)
            XCTAssertEqual(grant.contract.sourceSHA, sourceSHA)
            XCTAssertEqual(grant.contract.bundleIdentifier, bundleID)
            XCTAssertEqual(grant.contract.sessionIDHashHex, sessionHash)
            XCTAssertEqual(grant.contract.receiverGeneration, 7)
            XCTAssertEqual(grant.contract.expectedPeerIdentityHashHex, peerHash)
            XCTAssertEqual(grant.contract.expectedHostConnectionGeneration, 1)

            let receipt = MacOpticalEvidenceLaunchLoader.receiptURL(for: fixture.config)
            let attributes = try FileManager.default.attributesOfItem(atPath: receipt.path)
            XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.uint16Value, 0o600)
            let object = try XCTUnwrap(
                JSONSerialization.jsonObject(with: Data(contentsOf: receipt)) as? [String: Any]
            )
            XCTAssertEqual(
                Set(object.keys),
                ["contract", "classification", "bindingSha256", "claimedAtUnixSeconds"]
            )
            XCTAssertEqual(object["contract"] as? String,
                           "superconnect.mac-optical-evidence-consume.v1")
            XCTAssertEqual(
                object["classification"] as? String,
                "CONSUMED_NOT_HANDSHAKED_NOT_PRESENTATION_EVIDENCE"
            )
            XCTAssertEqual((object["bindingSha256"] as? String)?.count, 64)
            let raw = try String(contentsOf: receipt, encoding: .utf8)
            XCTAssertFalse(raw.contains(fixture.config.path))
            XCTAssertFalse(raw.contains(sessionHash))
            XCTAssertFalse(raw.contains(peerHash))
            XCTAssertFalse(raw.contains("peer-raw-identity"))
        }
    }

    func testSecondIndependentLoaderCannotClaimConsumedConfig() throws {
        try withFixture { fixture in
            _ = try fixture.loader.load(path: fixture.config.path)
            let second = loader(effectiveUID: geteuid())
            XCTAssertThrowsError(try second.load(path: fixture.config.path)) { error in
                XCTAssertEqual(error as? MacOpticalEvidenceLaunchError, .alreadyConsumed)
            }
        }
    }

    func testTwoProcessesRaceAdjacentOExclAndSwiftLoaderHonorsWinner() throws {
        try withFixture { fixture in
            let receipt = MacOpticalEvidenceLaunchLoader.receiptURL(for: fixture.config)
            let script = """
            import errno, os, sys
            parent = os.open(sys.argv[1], os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
            try:
                fd = os.open(sys.argv[2], os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW,
                             0o600, dir_fd=parent)
                os.write(fd, b'process-winner\\n'); os.fsync(fd); os.close(fd); os.fsync(parent)
                raise SystemExit(0)
            except OSError as exc:
                raise SystemExit(17 if exc.errno == errno.EEXIST else 18)
            finally:
                os.close(parent)
            """
            let processes = (0..<2).map { _ -> Process in
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
                process.arguments = ["-c", script, fixture.parent.path, receipt.lastPathComponent]
                return process
            }
            try processes.forEach { try $0.run() }
            processes.forEach { $0.waitUntilExit() }
            XCTAssertEqual(processes.map(\.terminationStatus).sorted(), [0, 17])
            XCTAssertThrowsError(try fixture.loader.load(path: fixture.config.path)) { error in
                XCTAssertEqual(error as? MacOpticalEvidenceLaunchError, .alreadyConsumed)
            }
        }
    }

    func testEmptyCrashPoisonAndPreexistingReceiptSymlinkStayConsumed() throws {
        try withFixture { fixture in
            let receipt = MacOpticalEvidenceLaunchLoader.receiptURL(for: fixture.config)
            XCTAssertTrue(FileManager.default.createFile(atPath: receipt.path, contents: Data()))
            XCTAssertEqual(chmod(receipt.path, 0o600), 0)
            XCTAssertThrowsError(try fixture.loader.load(path: fixture.config.path)) { error in
                XCTAssertEqual(error as? MacOpticalEvidenceLaunchError, .alreadyConsumed)
            }
        }
        try withFixture { fixture in
            let receipt = MacOpticalEvidenceLaunchLoader.receiptURL(for: fixture.config)
            let target = fixture.parent.appendingPathComponent("unrelated")
            try Data("owned".utf8).write(to: target)
            XCTAssertEqual(target.path.withCString { source in
                receipt.path.withCString { link in Darwin.symlink(source, link) }
            }, 0)
            XCTAssertThrowsError(try fixture.loader.load(path: fixture.config.path)) { error in
                XCTAssertEqual(error as? MacOpticalEvidenceLaunchError, .alreadyConsumed)
            }
            XCTAssertEqual(try String(contentsOf: target, encoding: .utf8), "owned")
        }
    }

    func testRelativePathSymlinkDirectoryAndNonRegularInputsAreRejected() throws {
        try withFixture { fixture in
            XCTAssertThrowsError(try fixture.loader.load(path: "config.json")) { error in
                XCTAssertEqual(error as? MacOpticalEvidenceLaunchError, .pathNotAbsolute)
            }

            let linkURL = fixture.parent.appendingPathComponent("config-link.json")
            let linked = fixture.config.path.withCString { target in
                linkURL.path.withCString { link in Darwin.symlink(target, link) }
            }
            XCTAssertEqual(linked, 0)
            XCTAssertThrowsError(try fixture.loader.load(path: linkURL.path)) { error in
                XCTAssertEqual(error as? MacOpticalEvidenceLaunchError, .symlinkRejected)
            }

            let directory = fixture.parent.appendingPathComponent("not-a-file")
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
            XCTAssertThrowsError(try fixture.loader.load(path: directory.path)) { error in
                XCTAssertEqual(error as? MacOpticalEvidenceLaunchError, .notRegularFile)
            }
        }
    }

    func testSymlinkAncestorAndHardlinkAreRejected() throws {
        try withFixture { fixture in
            let aliasRoot = fixture.parent.deletingLastPathComponent()
                .appendingPathComponent("sc-optical-alias-\(UUID().uuidString)", isDirectory: true)
            let linked = fixture.parent.path.withCString { target in
                aliasRoot.path.withCString { link in Darwin.symlink(target, link) }
            }
            XCTAssertEqual(linked, 0)
            defer { try? FileManager.default.removeItem(at: aliasRoot) }
            let aliasedConfig = aliasRoot.appendingPathComponent(fixture.config.lastPathComponent)
            XCTAssertThrowsError(try fixture.loader.load(path: aliasedConfig.path)) { error in
                XCTAssertEqual(error as? MacOpticalEvidenceLaunchError, .symlinkRejected)
            }

            let hardlink = fixture.parent.appendingPathComponent("hardlink.json")
            XCTAssertEqual(fixture.config.path.withCString { source in
                hardlink.path.withCString { target in Darwin.link(source, target) }
            }, 0)
            XCTAssertThrowsError(try fixture.loader.load(path: hardlink.path)) { error in
                XCTAssertEqual(error as? MacOpticalEvidenceLaunchError, .hardlinkRejected)
            }
        }
    }

    func testModeOwnerAndPrivateParentAreEnforced() throws {
        try withFixture { fixture in
            XCTAssertEqual(chmod(fixture.config.path, 0o644), 0)
            XCTAssertThrowsError(try fixture.loader.load(path: fixture.config.path)) { error in
                guard case .invalidFileMode = error as? MacOpticalEvidenceLaunchError else {
                    return XCTFail("unexpected error: \(error)")
                }
            }
        }
        try withFixture { fixture in
            let wrongOwner = loader(effectiveUID: geteuid() &+ 1)
            XCTAssertThrowsError(try wrongOwner.load(path: fixture.config.path)) { error in
                XCTAssertEqual(error as? MacOpticalEvidenceLaunchError, .ownerMismatch)
            }
        }
        try withFixture { fixture in
            XCTAssertEqual(chmod(fixture.parent.path, 0o755), 0)
            XCTAssertThrowsError(try fixture.loader.load(path: fixture.config.path)) { error in
                XCTAssertEqual(error as? MacOpticalEvidenceLaunchError, .privateParentRequired)
            }
        }
    }

    func testDuplicateUnknownAndMalformedJSONAreRejectedBeforeReceipt() throws {
        let mutations: [(String, MacOpticalEvidenceLaunchError)] = [
            ("\"sourceSha\":\"\(sourceSHA)\",\"sourceSha\":\"\(sourceSHA)\"",
             .duplicateJSONKey("sourceSha")),
            ("\"sourceSha\":\"\(sourceSHA)\",\"source\\u0053ha\":\"\(sourceSHA)\"",
             .duplicateJSONKey("sourceSha")),
            ("\"unknown\":\"value\"", .unknownJSONKey("unknown")),
            ("\"contract\":true", .invalidJSON),
            ("\"expectedHostConnectionGeneration\":1.5", .invalidJSON),
            ("\"expectedHostConnectionGeneration\":01", .invalidJSON),
            ("\"expectedHostConnectionGeneration\":1e2", .invalidJSON),
            ("\"expectedHostConnectionGeneration\":-1", .invalidJSON),
            ("\"contract\":{}", .invalidJSON),
            ("\"contract\":[]", .invalidJSON),
        ]
        for (member, expected) in mutations {
            try withFixture(json: "{\(member)}") { fixture in
                XCTAssertThrowsError(try fixture.loader.load(path: fixture.config.path)) { error in
                    XCTAssertEqual(error as? MacOpticalEvidenceLaunchError, expected)
                }
                XCTAssertFalse(FileManager.default.fileExists(
                    atPath: MacOpticalEvidenceLaunchLoader.receiptURL(for: fixture.config).path
                ))
            }
        }
    }

    func testExpiredAndWrongBuildBindingsFailBeforeConsumption() throws {
        let cases: [[String: String]] = [
            ["expiresAtUnixSeconds": String(now)],
            ["expiresAtUnixSeconds": String(now + 601)],
            ["sourceSha": String(repeating: "a", count: 40)],
            ["bundleIdentifier": "com.attacker.other"],
            ["executableSha256": String(repeating: "b", count: 64)],
        ]
        for replacements in cases {
            try withFixture(json: configJSON(replacing: replacements)) { fixture in
                XCTAssertThrowsError(try fixture.loader.load(path: fixture.config.path))
                XCTAssertFalse(FileManager.default.fileExists(
                    atPath: MacOpticalEvidenceLaunchLoader.receiptURL(for: fixture.config).path
                ))
            }
        }
    }

    func testTamperedSessionPeerHashGenerationAndContractFailStrictDecode() throws {
        let cases: [[String: String]] = [
            ["contract": "wrong.contract"],
            ["sessionIdSha256": "00"],
            ["receiverGeneration": "0"],
            ["expectedPeerIdentityHashSha256": "ff"],
            ["expectedHostConnectionGeneration": "0"],
        ]
        for replacements in cases {
            try withFixture(json: configJSON(replacing: replacements)) { fixture in
                XCTAssertThrowsError(try fixture.loader.load(path: fixture.config.path))
            }
        }
    }

    private enum ProbeError: Error { case unexpectedLoad }

    private struct Fixture {
        let parent: URL
        let config: URL
        let loader: MacOpticalEvidenceLaunchLoader
    }

    private func withFixture(
        json: String? = nil,
        body: (Fixture) throws -> Void
    ) throws {
        let lexicalParent = FileManager.default.temporaryDirectory
            .appendingPathComponent("sc-optical-launch-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: lexicalParent,
            withIntermediateDirectories: false,
            attributes: [.posixPermissions: NSNumber(value: UInt16(0o700))]
        )
        let parent = try fullyResolved(lexicalParent)
        defer { try? FileManager.default.removeItem(at: parent) }
        XCTAssertEqual(chmod(parent.path, 0o700), 0)
        let config = parent.appendingPathComponent("session.json")
        try Data((json ?? configJSON()).utf8).write(to: config, options: .withoutOverwriting)
        XCTAssertEqual(chmod(config.path, 0o600), 0)
        try body(Fixture(parent: parent, config: config, loader: loader(effectiveUID: geteuid())))
    }

    private func fullyResolved(_ url: URL) throws -> URL {
        guard let pointer = realpath(url.path, nil) else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        defer { free(pointer) }
        return URL(fileURLWithPath: String(cString: pointer), isDirectory: true)
    }

    private func loader(effectiveUID: uid_t) -> MacOpticalEvidenceLaunchLoader {
        MacOpticalEvidenceLaunchLoader(
            identity: MacOpticalEvidenceProcessIdentity(
                sourceSHA: sourceSHA,
                bundleIdentifier: bundleID,
                executableSHA256: executableSHA,
                buildIsDirty: false,
                effectiveUID: effectiveUID
            ),
            nowUnixSeconds: { self.now }
        )
    }

    private func fixtureGrant() throws -> MacOpticalEvidenceLaunchGrant {
        try MacOpticalEvidenceLaunchGrant(
            contract: MacOpticalEvidenceLaunchContract(
                sourceSHA: sourceSHA,
                bundleIdentifier: bundleID,
                executableSHA256: executableSHA,
                sessionIDHashHex: sessionHash,
                receiverGeneration: 7,
                expectedPeerIdentityHashHex: peerHash,
                expectedHostConnectionGeneration: 1,
                expiresAtUnixSeconds: now + 60
            ),
            bindingHashHex: String(repeating: "5", count: 64),
            claimedAtUnixSeconds: now
        )
    }

    private func configJSON(replacing replacements: [String: String] = [:]) -> String {
        let strings = [
            "contract": "superconnect.mac-optical-evidence-launch.v1",
            "sourceSha": sourceSHA,
            "bundleIdentifier": bundleID,
            "executableSha256": executableSHA,
            "sessionIdSha256": sessionHash,
            "expectedPeerIdentityHashSha256": peerHash,
        ].merging(replacements) { _, replacement in replacement }
        let generation = replacements["expectedHostConnectionGeneration"] ?? "1"
        let receiverGeneration = replacements["receiverGeneration"] ?? "7"
        let expiration = replacements["expiresAtUnixSeconds"] ?? String(now + 60)
        return """
        {
          "contract":"\(strings["contract"]!)",
          "sourceSha":"\(strings["sourceSha"]!)",
          "bundleIdentifier":"\(strings["bundleIdentifier"]!)",
          "executableSha256":"\(strings["executableSha256"]!)",
          "sessionIdSha256":"\(strings["sessionIdSha256"]!)",
          "receiverGeneration":\(receiverGeneration),
          "expectedPeerIdentityHashSha256":"\(strings["expectedPeerIdentityHashSha256"]!)",
          "expectedHostConnectionGeneration":\(generation),
          "expiresAtUnixSeconds":\(expiration)
        }
        """
    }
}
