import Foundation
import XCTest
import SuperconnectCore
@testable import SuperconnectPrivateReverseSink

final class MacPrivateSessionControlWireTests: XCTestCase {
    private let publicKey = Data([4]) + Data(repeating: 0x22, count: 64)

    func testCurrentSourceHelloAndAuthDecodeToOwnerTaggedSessionEvents() throws {
        let driver = makeDriver(owner: 7, wireGeneration: 70, sessionGeneration: 41)
        let hello = """
        {"type":"hello","role":"mac","protocolVersion":2,"authVersion":1,"recordVersion":1,"app":"superconnect","peerId":"pad-host","platform":"macos","deviceName":"Pad Host","pairingToken":"ble-nearby-token","supportedRoles":["host"],"desiredRole":"host","projectionMode":"extend","udpVideoVersion":2,"frameMetaVersion":2,"caps":{"codecs":["h264"],"maxWidth":3840,"maxHeight":2160,"hidpi":true},"ephPub":"\(publicKey.base64EncodedString())","capabilityNegotiationVersion":1}
        """

        let first = try driver.receive(.control(flags: 0, payload: Data(hello.utf8))).get()
        XCTAssertEqual(first.context.owner.rawValue, 7)
        XCTAssertEqual(first.context.wireGeneration.rawValue, 70)
        XCTAssertEqual(first.context.sessionGeneration.rawValue, 41)
        XCTAssertEqual(first.event, .peerHello(.init(
            identity: try PortableSessionIdentity("pad-host"),
            protocolVersion: 2,
            recordVersion: 1,
            frameMetaVersion: 2,
            authVersion: 1,
            pairingToken: "ble-nearby-token",
            peerEnrollmentPublicKey: publicKey,
            capabilityNegotiationVersion: 1
        )))

        let proof = Data(repeating: 0x33, count: 32)
        let challenge = Data(repeating: 0x44, count: 32)
        let auth = """
        {"type":"auth","proof":"\(proof.base64EncodedString())","macNonce":"\(challenge.base64EncodedString())"}
        """
        let second = try driver.receive(.control(flags: 0, payload: Data(auth.utf8))).get()
        XCTAssertEqual(second.event, .peerAuth(.init(proof: proof, peerChallenge: challenge)))
    }

    func testReliableSourceBaselineAcceptsZeroOptionalFeatureVersions() throws {
        let driver = makeDriver(owner: 8, wireGeneration: 71, sessionGeneration: 42)
        let payload = json(
            #"{"type":"hello","peerId":"source","protocolVersion":2,"udpVideoVersion":0,"frameMetaVersion":2,"mediaRecoveryVersion":0,"capabilityNegotiationVersion":1}"#
        )

        let tagged = try driver.receive(.control(flags: 0, payload: payload)).get()
        XCTAssertEqual(tagged.context.owner.rawValue, 8)
        guard case .peerHello(let hello) = tagged.event else {
            return XCTFail("reliable source baseline did not decode as hello")
        }
        XCTAssertEqual(hello.identity.rawValue, "source")
        XCTAssertEqual(hello.protocolVersion, 2)
        XCTAssertEqual(hello.frameMetaVersion, 2)
        XCTAssertEqual(hello.capabilityNegotiationVersion, 1)
    }

    func testCurrentSourceMediaRequiresExplicitV2WhileLegacyV1RemainsAdmissible() throws {
        for (index, payload) in [
            #"{"type":"hello","peerId":"source","protocolVersion":2}"#,
            #"{"type":"hello","peerId":"source","protocolVersion":2,"frameMetaVersion":1}"#,
        ].enumerated() {
            let driver = makeDriver(
                owner: UInt64(40 + index),
                wireGeneration: UInt64(140 + index),
                sessionGeneration: UInt64(240 + index)
            )
            XCTAssertEqual(failure(tryResult: driver.receive(.control(
                flags: 0,
                payload: json(payload)
            ))).reason, .invalidValue)
        }

        let legacy = makeDriver(owner: 50, wireGeneration: 150, sessionGeneration: 250)
        let event = try legacy.receive(.control(
            flags: 0,
            payload: json(#"{"type":"hello","peerId":"legacy-source","protocolVersion":1}"#)
        )).get()
        guard case .peerHello(let hello) = event.event else {
            return XCTFail("legacy hello did not remain admissible")
        }
        XCTAssertEqual(hello.protocolVersion, 1)
        XCTAssertNil(hello.frameMetaVersion)
    }

    func testSourceCapabilityEnvelopeRoundTripsThroughStrictOwnerWire() throws {
        let driver = makeDriver(owner: 7, wireGeneration: 70, sessionGeneration: 41)
        let message = PortableCapabilityMessage(
            kind: .offer,
            generation: PortableCapabilityGeneration(rawValue: 9_001)!,
            negotiationVersion: portableCapabilityNegotiationVersion,
            authorizedCapabilities: [.mediaHost, .projectionMirror, .transportTCP],
            offererRole: .host,
            selectorRole: .receiver,
            projection: .mirror,
            transport: .tcp
        )
        let outbound = try driver.encode(.capability(message)).get()
        let record = FrameCodec.encode(channel: .control, payload: outbound.payload)
        let decoded = try XCTUnwrap(try FrameDecoder().push(record).first)
        let tagged = try driver.receive(.control(
            flags: decoded.flags,
            payload: decoded.payload
        )).get()
        XCTAssertEqual(tagged.context, driver.context)
        XCTAssertEqual(tagged.event, .capability(message))
    }

    func testCapabilityEnvelopeUnknownDuplicateAndOverflowFailClosed() {
        let valid = #""kind":"offer","generation":"9","version":1,"capabilities":"65537","offererRole":"host","selectorRole":"receiver","projection":"extend","transport":"tcp""#
        let cases: [(String, MacPrivateSessionControlWireFailureReason)] = [
            (#"{"type":"capability","future":1,"capabilityEnvelope":{\#(valid)}}"#, .invalidValue),
            (#"{"type":"capability","capabilityEnvelope":{\#(valid),"future":1}}"#, .invalidValue),
            (#"{"type":"capability","capabilityEnvelope":{"kind":"offer"}}"#, .invalidValue),
            (#"{"type":"capability","capabilityEnvelope":{"kind":"offer","kind":"commit","generation":"9","version":1,"capabilities":"65537","offererRole":"host","selectorRole":"receiver","projection":"extend","transport":"tcp"}}"#, .duplicateField),
            (#"{"type":"capability","capabilityEnvelope":{"kind":"offer","generation":"09","version":1,"capabilities":"65537","offererRole":"host","selectorRole":"receiver","projection":"extend","transport":"tcp"}}"#, .invalidValue),
            (#"{"type":"capability","capabilityEnvelope":{"kind":"offer","generation":"18446744073709551616","version":1,"capabilities":"65537","offererRole":"host","selectorRole":"receiver","projection":"extend","transport":"tcp"}}"#, .invalidValue),
            (#"{"type":"capability","capabilityEnvelope":{"kind":"offer","generation":"9","version":65536,"capabilities":"65537","offererRole":"host","selectorRole":"receiver","projection":"extend","transport":"tcp"}}"#, .invalidValue),
            (#"{"type":"capability","capabilityEnvelope":{"kind":"offer","generation":"9","version":1,"capabilities":"9223372036854775808","offererRole":"host","selectorRole":"receiver","projection":"extend","transport":"tcp"}}"#, .invalidValue),
        ]
        for (index, item) in cases.enumerated() {
            let driver = makeDriver(
                owner: UInt64(index + 20),
                wireGeneration: UInt64(index + 120),
                sessionGeneration: UInt64(index + 220)
            )
            XCTAssertEqual(failure(tryResult: driver.receive(.control(
                flags: 0,
                payload: json(item.0)
            ))).reason, item.1, item.0)
        }
    }

    func testMalformedControlClassesFailClosedAndPoisonOnlyTheirDriver() throws {
        let oversized = Data(repeating: 0x20, count: MacPrivateSessionControlWireCodec.maxPayloadBytes + 1)
        let cases: [(String, Data, MacPrivateSessionControlWireFailureReason)] = [
            ("unknown-type", json(#"{"type":"future","peerId":"peer"}"#), .unknownMessageType),
            ("unknown-field", json(#"{"type":"hello","peerId":"peer","future":1}"#), .invalidValue),
            ("missing", json(#"{"type":"hello"}"#), .invalidValue),
            ("duplicate", json(#"{"type":"hello","type":"hello","peerId":"peer"}"#), .duplicateField),
            ("escaped-duplicate", json(#"{"type":"hello","t\u0079pe":"hello","peerId":"peer"}"#), .duplicateField),
            ("oversized", oversized, .payloadTooLarge),
            ("invalid-utf8", Data([0x7b, 0xff, 0x7d]), .invalidUTF8),
            ("negative", json(#"{"type":"hello","peerId":"peer","protocolVersion":-1}"#), .invalidValue),
            ("fraction", json(#"{"type":"hello","peerId":"peer","protocolVersion":1.5}"#), .invalidValue),
            ("overflow", json(#"{"type":"hello","peerId":"peer","protocolVersion":18446744073709551616}"#), .invalidValue),
            ("boolean", json(#"{"type":"hello","peerId":"peer","protocolVersion":true}"#), .invalidValue),
            ("auth-missing", json(#"{"type":"auth","proof":"AA=="}"#), .invalidValue),
            ("auth-base64", json(#"{"type":"auth","proof":"?","macNonce":"AA=="}"#), .invalidValue),
        ]

        for (index, item) in cases.enumerated() {
            let driver = makeDriver(
                owner: UInt64(index + 1),
                wireGeneration: UInt64(index + 101),
                sessionGeneration: UInt64(index + 201)
            )
            let first = failure(tryResult: driver.receive(.control(flags: 0, payload: item.1)))
            XCTAssertEqual(first.context.owner.rawValue, UInt64(index + 1), item.0)
            XCTAssertEqual(first.reason, item.2, item.0)
            let second = failure(tryResult: driver.receive(validHelloFrame(peer: "still-rejected")))
            XCTAssertEqual(second, first, "\(item.0) did not remain poisoned")
        }

        let flagged = makeDriver(owner: 90, wireGeneration: 91, sessionGeneration: 92)
        XCTAssertEqual(failure(tryResult: flagged.receive(.control(
            flags: 1,
            payload: json(#"{"type":"hello","peerId":"peer"}"#)
        ))).reason, .invalidControlFlags)
        let wrongChannel = makeDriver(owner: 93, wireGeneration: 94, sessionGeneration: 95)
        XCTAssertEqual(failure(tryResult: wrongChannel.receive(.input(
            flags: 0,
            payload: Data()
        ))).reason, .nonControlFrame)
    }

    func testTwoOwnersAndGenerationsRemainIsolated() throws {
        let bad = makeDriver(owner: 1, wireGeneration: 11, sessionGeneration: 21)
        let good = makeDriver(owner: 2, wireGeneration: 12, sessionGeneration: 22)

        let badFailure = failure(tryResult: bad.receive(.control(
            flags: 0,
            payload: json(#"{"type":"hello","type":"auth","peerId":"bad"}"#)
        )))
        XCTAssertEqual(badFailure.context.owner.rawValue, 1)
        XCTAssertEqual(badFailure.context.wireGeneration.rawValue, 11)

        let goodEvent = try good.receive(validHelloFrame(peer: "good")).get()
        XCTAssertEqual(goodEvent.context.owner.rawValue, 2)
        XCTAssertEqual(goodEvent.context.wireGeneration.rawValue, 12)
        XCTAssertEqual(goodEvent.context.sessionGeneration.rawValue, 22)
    }

    func testExistingResponderCommandsEncodeExactControlPayloads() throws {
        let driver = makeDriver(owner: 9, wireGeneration: 90, sessionGeneration: 41)
        let challenge = Data(repeating: 0x55, count: 32)
        let peerKey = Data([4]) + Data(repeating: 0x66, count: 64)
        let hello = MacPrivateResponderHelloAck(
            generation: sessionGeneration(41),
            identity: "mac-sink",
            mediaRole: .receiver,
            frameMetaVersion: 2,
            authVersion: 1,
            challenge: challenge,
            enrollment: true,
            localEnrollmentPublicKey: peerKey
        )
        let helloPayload = try driver.encode(.helloAck(hello)).get()
        XCTAssertEqual(helloPayload.context.owner.rawValue, 9)
        XCTAssertEqual(String(decoding: helloPayload.payload, as: UTF8.self),
            #"{"type":"hello_ack","role":"mac","protocolVersion":2,"authVersion":1,"recordVersion":1,"app":"superconnect","peerId":"mac-sink","platform":"macos","supportedRoles":["receiver"],"acceptedRole":"receiver","capabilityNegotiationVersion":1,"capabilityIntentNegotiationVersion":2,"frameMetaVersion":2,"ephPub":"\#(peerKey.base64EncodedString())","nonce":"\#(challenge.base64EncodedString())","needsPairing":true}"#)

        let pair = MacPrivateResponderPairSecretControl(
            generation: sessionGeneration(41),
            encryptedSecret: Data(repeating: 2, count: 48),
            salt: Data(repeating: 3, count: 16),
            nonce: Data(repeating: 4, count: 12)
        )
        XCTAssertEqual(String(decoding: try driver.encode(.pairSecret(pair)).get().payload, as: UTF8.self),
            #"{"type":"pair_secret","encSecret":"AgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgIC","salt":"AwMDAwMDAwMDAwMDAwMDAw==","aeadNonce":"BAQEBAQEBAQEBAQE"}"#)

        let context = MacPrivateResponderOperationContext(
            generation: sessionGeneration(41),
            operation: PortableSessionOperationID(rawValue: 8)!
        )
        let auth = MacPrivateResponderFinalAuthAck(context: context, proof: Data(repeating: 1, count: 32))
        XCTAssertEqual(String(decoding: try driver.encode(.authAck(auth)).get().payload, as: UTF8.self),
            #"{"type":"auth_ack","proof":"AQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQE="}"#)

        let final = MacPrivateResponderFinalHelloAck(
            context: context,
            identity: "mac-sink",
            mediaRole: .receiver,
            frameMetaVersion: 2
        )
        XCTAssertEqual(String(decoding: try driver.encode(.finalHelloAck(final)).get().payload, as: UTF8.self),
            #"{"type":"hello_ack","role":"mac","protocolVersion":2,"recordVersion":1,"app":"superconnect","peerId":"mac-sink","platform":"macos","supportedRoles":["receiver"],"acceptedRole":"receiver","capabilityNegotiationVersion":1,"capabilityIntentNegotiationVersion":2,"frameMetaVersion":2}"#)
    }

    func testRequestKeyframeMatchesExactAndroidSourceControlBytesAndGenerationFence() throws {
        let driver = makeDriver(owner: 10, wireGeneration: 91, sessionGeneration: 41)
        let request = MacPrivateResponderRequestKeyframeControl(
            generation: sessionGeneration(41)
        )
        let encoded = try driver.encode(.requestKeyframe(request)).get()

        XCTAssertEqual(encoded.context, driver.context)
        XCTAssertEqual(encoded.payload, Data(#"{"type":"request_keyframe"}"#.utf8))

        let stale = MacPrivateResponderRequestKeyframeControl(
            generation: sessionGeneration(42)
        )
        XCTAssertEqual(
            failure(tryResult: driver.encode(.requestKeyframe(stale))).reason,
            .staleSessionGeneration
        )
    }

    func testStaleOutboundSessionGenerationFailsClosedWithoutBytes() throws {
        let stale = makeDriver(owner: 3, wireGeneration: 30, sessionGeneration: 41)
        let command = MacPrivateResponderFinalAuthAck(
            context: .init(
                generation: sessionGeneration(42),
                operation: PortableSessionOperationID(rawValue: 1)!
            ),
            proof: Data(repeating: 1, count: 32)
        )
        let failed = failure(tryResult: stale.encode(.authAck(command)))
        XCTAssertEqual(failed.reason, .staleSessionGeneration)
        XCTAssertEqual(failed.context.sessionGeneration.rawValue, 41)

        let healthy = makeDriver(owner: 4, wireGeneration: 31, sessionGeneration: 42)
        XCTAssertNoThrow(try healthy.encode(.authAck(command)).get())
    }

    private func makeDriver(
        owner: UInt64,
        wireGeneration: UInt64,
        sessionGeneration: UInt64
    ) -> MacPrivateSessionControlWireDriver {
        MacPrivateSessionControlWireDriver(context: .init(
            owner: MacReceiverTransportOwnerID(rawValue: owner)!,
            wireGeneration: MacReceiverWireGeneration(rawValue: wireGeneration)!,
            sessionGeneration: self.sessionGeneration(sessionGeneration)
        ))
    }

    private func validHelloFrame(peer: String) -> MacReceiverWireFrame {
        .control(flags: 0, payload: json("{\"type\":\"hello\",\"peerId\":\"\(peer)\"}"))
    }

    private func sessionGeneration(_ value: UInt64) -> PortableSessionGeneration {
        PortableSessionGeneration(rawValue: value)!
    }

    private func json(_ value: String) -> Data { Data(value.utf8) }

    private func failure<Value>(
        tryResult: Result<Value, MacPrivateSessionControlWireFailure>
    ) -> MacPrivateSessionControlWireFailure {
        guard case .failure(let failure) = tryResult else {
            XCTFail("expected fail-closed result")
            fatalError("test continuation after missing failure")
        }
        return failure
    }
}
