import Foundation
import Network

private enum SourceCheckError: Error {
    case failed(String)
}

private final class InMemoryPairStore: IPadPairSecretStoring, @unchecked Sendable {
    var values: [String: Data]

    init(_ values: [String: Data]) {
        self.values = values
    }

    func pairSecret(for peerID: String) throws -> Data? {
        values[peerID]
    }

    func storePairSecretIfAbsent(_ secret: Data, for peerID: String) throws {
        if let current = values[peerID], current != secret {
            throw SourceCheckError.failed("pair secret was replaced")
        }
        values[peerID] = secret
    }
}

private final class LinkedTransport: IPadByteTransport, @unchecked Sendable {
    struct Pending {
        let bytes: Data
        let completion: @Sendable (Bool) -> Void
        var delivered = false
    }

    weak var peer: LinkedTransport?
    var onBytes: (@Sendable (Data) -> Void)?
    var onState: (@Sendable (IPadTransportState) -> Void)?
    private(set) var pending = [Pending]()
    private(set) var sent = [Data]()
    private(set) var cancelled = false

    func start() {
        onState?(.ready)
    }

    func send(_ bytes: Data, completion: @escaping @Sendable (Bool) -> Void) {
        sent.append(bytes)
        pending.append(.init(bytes: bytes, completion: completion))
    }

    func cancel() {
        guard !cancelled else { return }
        cancelled = true
        onState?(.cancelled)
    }

    func deliver(_ index: Int = 0) throws {
        guard pending.indices.contains(index) else {
            throw SourceCheckError.failed("linked transport write missing")
        }
        guard !pending[index].delivered else {
            throw SourceCheckError.failed("linked transport write delivered twice")
        }
        pending[index].delivered = true
        peer?.onBytes?(pending[index].bytes)
    }

    func complete(_ index: Int = 0, success: Bool = true) throws {
        guard pending.indices.contains(index) else {
            throw SourceCheckError.failed("linked transport completion missing")
        }
        let value = pending.remove(at: index)
        guard value.delivered || !success else {
            throw SourceCheckError.failed("successful write completed before delivery")
        }
        value.completion(success)
    }

    func inject(_ bytes: Data) {
        peer?.onBytes?(bytes)
    }
}

private final class SourceObservations: @unchecked Sendable {
    var sourceStates = [IPadSourceSessionState]()
    var receiverStates = [IPadResponderState]()
    var receiverVideo = [IPadVideoAccessUnit]()
    var keyframeRequestReasons = [UInt32]()
}

@main
enum IPadSourceCanonicalRuntimeCheck {
    static func main() throws {
        try IPadCoreABI.validate()
        try checkConnectionLossRecovery()
        try checkManualHostPortRecoveryDial()
        try checkPairedSourceLoopback()
        print("ipados_source_canonical_runtime_ok")
    }

    private static func checkConnectionLossRecovery() throws {
        let owner = try IPadSourceConnectionRecoveryOwner(firstRequestID: 100)
        let started = try owner.start()
        guard let firstDiscovery = started.compactMap({ effect -> UInt64? in
            if case .refreshDiscovery(let generation) = effect { return generation }
            return nil
        }).first else {
            throw SourceCheckError.failed("connection recovery start did not request discovery")
        }
        let path = try owner.pathChanged(generation: 1, available: true)
        let discovery = path.compactMap { effect -> UInt64? in
            if case .refreshDiscovery(let generation) = effect { return generation }
            return nil
        }.first ?? firstDiscovery
        let firstDialEffects = try owner.endpointObserved(generation: discovery, endpoint: 7)
        guard let firstAttempt = firstDialEffects.compactMap({ effect -> UInt64? in
            if case .dial(let attempt, 7, .preferred) = effect { return attempt }
            return nil
        }).first else {
            throw SourceCheckError.failed("connection recovery did not dial observed endpoint")
        }
        let firstConnectedEffects = try owner.dialSucceeded(attempt: firstAttempt)
        guard let firstSession = firstConnectedEffects.compactMap({ effect -> UInt64? in
            if case .connected(let session) = effect { return session }
            return nil
        }).first else {
            throw SourceCheckError.failed("connection recovery did not publish first session")
        }
        let lost = try owner.connectionLost(session: firstSession, failure: .networkDown)
        try require(lost.contains(.closeSession(firstSession)),
                    "connection loss did not close the stale session")
        guard let recoveryDiscovery = lost.compactMap({ effect -> UInt64? in
            if case .refreshDiscovery(let generation) = effect { return generation }
            return nil
        }).first else {
            throw SourceCheckError.failed("connection loss did not refresh discovery")
        }
        let secondDialEffects = try owner.endpointObserved(
            generation: recoveryDiscovery, endpoint: 7)
        guard let secondAttempt = secondDialEffects.compactMap({ effect -> UInt64? in
            if case .dial(let attempt, 7, .preferred) = effect { return attempt }
            return nil
        }).first else {
            throw SourceCheckError.failed("connection recovery did not redial observed endpoint")
        }
        let recovered = try owner.dialSucceeded(attempt: secondAttempt)
        guard let secondSession = recovered.compactMap({ effect -> UInt64? in
            if case .connected(let session) = effect { return session }
            return nil
        }).first else {
            throw SourceCheckError.failed("connection recovery did not publish replacement session")
        }
        let snapshot = try owner.snapshot()
        try require(secondSession != firstSession && snapshot.session == secondSession,
                    "connection recovery retained the stale session generation")
    }

    private static func checkManualHostPortRecoveryDial() throws {
        let selectedEndpoint = NWEndpoint.hostPort(
            host: NWEndpoint.Host("127.0.0.1"), port: NWEndpoint.Port(rawValue: 45_678)!
        )
        guard case .hostPort = selectedEndpoint else {
            throw SourceCheckError.failed("manual endpoint was not a host-port endpoint")
        }
        try require(
            ipadosSourceShouldObserveEndpoint(
                selectedEndpoint, pathAvailable: true, discoveredEndpoints: []
            ),
            "manual host-port endpoint was not selected for observation"
        )
        try require(
            !ipadosSourceShouldObserveEndpoint(
                selectedEndpoint, pathAvailable: false, discoveredEndpoints: []
            ),
            "manual host-port endpoint bypassed unavailable path"
        )
        let bonjourEndpoint = NWEndpoint.service(
            name: "receiver", type: "_superconnect._tcp", domain: "local.", interface: nil
        )
        try require(
            ipadosSourceShouldObserveEndpoint(
                bonjourEndpoint, pathAvailable: true, discoveredEndpoints: [bonjourEndpoint]
            ),
            "discovered Bonjour endpoint was rejected"
        )
        try require(
            !ipadosSourceShouldObserveEndpoint(
                bonjourEndpoint, pathAvailable: true, discoveredEndpoints: []
            ),
            "undiscovered Bonjour endpoint was selected"
        )
        let owner = try IPadSourceConnectionRecoveryOwner(firstRequestID: 200)
        let started = try owner.start()
        guard let firstDiscovery = started.compactMap({ effect -> UInt64? in
            if case .refreshDiscovery(let generation) = effect { return generation }
            return nil
        }).first else {
            throw SourceCheckError.failed("manual endpoint recovery did not request discovery")
        }
        let path = try owner.pathChanged(generation: 1, available: true)
        let discovery = path.compactMap { effect -> UInt64? in
            if case .refreshDiscovery(let generation) = effect { return generation }
            return nil
        }.first ?? firstDiscovery
        let dialEffects = try owner.endpointObserved(generation: discovery, endpoint: 1)
        guard dialEffects.contains(where: {
            if case .dial(_, 1, .preferred) = $0 { return true }
            return false
        }) else {
            throw SourceCheckError.failed("manual host-port selection did not reach recovery dial")
        }
    }

    private static func checkPairedSourceLoopback() throws {
        let sourceID = "source-1"
        let receiverID = "receiver-1"
        let pairSecret = Data((0..<32).map { UInt8($0 ^ 0x5a) })
        let sourceTransport = LinkedTransport()
        let receiverTransport = LinkedTransport()
        sourceTransport.peer = receiverTransport
        receiverTransport.peer = sourceTransport
        let observations = SourceObservations()
        let source = try IPadSourceSession(
            transport: sourceTransport,
            secureStore: InMemoryPairStore([receiverID: pairSecret]),
            localPeerID: sourceID,
            deviceName: "Test iPad Source",
            videoConfig: .init(width: 2048, height: 1536, refreshRate: 60, lowLatency: true),
            streamEpoch: 77,
            generation: 901
        )
        let receiver = try IPadResponderSession(
            transport: receiverTransport,
            secureStore: InMemoryPairStore([sourceID: pairSecret]),
            localPeerID: receiverID,
            deviceName: "Test Receiver",
            screen: .init(width: 2048, height: 1536, scale: 2, maximumRefreshRate: 60),
            approval: { _, _, _ in
                fatalError("paired source unexpectedly requested enrollment")
            }
        )
        source.onState = { observations.sourceStates.append($0) }
        source.onKeyframeRequested = { observations.keyframeRequestReasons.append($0) }
        receiver.onState = { observations.receiverStates.append($0) }
        receiver.onVideo = { observations.receiverVideo.append($0) }

        let preflightVideo = Data([0, 0, 0, 1, 0x65, 0x88])
        try require(!source.sendVideo(preflightVideo, keyframe: true),
                    "source video was accepted before session start")
        try require(sourceTransport.sent.isEmpty, "pre-Ready video called transport.send")

        receiver.start()
        source.start()
        try require(sourceTransport.pending.count == 1,
                    "source hello write was not created")
        let sourceHello = try IPadCoreABI.decodeSessionHello(
            try framePayload(sourceTransport.pending[0].bytes)
        )
        try require(sourceHello.projection == UInt32(SC_SESSION_HELLO_PROJECTION_MIRROR_V1)
                    && sourceHello.capability_intent_version == 2,
                    "source Hello did not declare mirror intent-v2")
        try sourceTransport.deliver(0)
        try require(receiverTransport.pending.count == 1,
                    "receiver hello acknowledgement was not created")
        let receiverHello = try IPadCoreABI.decodeSessionHello(
            try framePayload(receiverTransport.pending[0].bytes)
        )
        try require(receiverHello.media_recovery_version == 1,
                    "iPad Receiver did not declare media recovery v1")
        try receiverTransport.deliver(0)
        try require(sourceTransport.pending.count == 2,
                    "source auth write was not created")
        try receiverTransport.complete(0)
        try sourceTransport.deliver(1)
        try require(receiverTransport.pending.count == 1,
                    "receiver auth acknowledgement was not created")
        let sourceAuth = try IPadCanonicalAuth.decode(try framePayload(sourceTransport.pending[1].bytes))
        let receiverAuthAck = try IPadCanonicalAuth.decode(
            try framePayload(receiverTransport.pending[0].bytes))
        guard case .auth(_, let sourceChallenge) = sourceAuth,
              case .authAck(let receiverProof) = receiverAuthAck else {
            throw SourceCheckError.failed("auth wire messages were not canonical")
        }
        try require(try IPadCanonicalAuth.verifyProof(
            receiverProof,
            secret: pairSecret,
            nonce: sourceChallenge,
            prover: receiverID,
            verifier: sourceID
        ), "responder auth proof did not verify in the loopback")
        try receiverTransport.deliver(0)
        try receiverTransport.complete(0)
        try sourceTransport.complete(1)
        try require(sourceTransport.pending.count == 2,
                    "source capability profile/offer was not created: state=\(source.state), "
                    + "sourcePending=\(sourceTransport.pending.count), "
                    + "receiverStates=\(observations.receiverStates)")
        try sourceTransport.deliver(1)
        try receiverTransport.deliver(0)
        try sourceTransport.complete(1)
        try receiverTransport.complete(0)
        try sourceTransport.deliver(1)
        try sourceTransport.complete(1)
        try require(receiverTransport.pending.count == 1,
                    "receiver capability selection was not created")
        try receiverTransport.deliver(0)
        try require(sourceTransport.pending.count == 2,
                    "source capability commit was not created")
        try sourceTransport.deliver(1)
        guard let intentSnapshot = try source.intentCapability?.snapshot() else {
            throw SourceCheckError.failed("source intent-v2 snapshot was unavailable")
        }
        try require(intentSnapshot.resolvedSourceTopology
                    == UInt8(SC_COLLABORATION_INTENT_SOURCE_MIRROR)
                    && intentSnapshot.bindingSourceTopology
                    == UInt8(SC_COLLABORATION_INTENT_SOURCE_MIRROR)
                    && intentSnapshot.bindingNegotiated,
                    "source intent-v2 binding did not resolve mirror")

        try require(!observations.sourceStates.contains(.ready("Test Receiver")),
                    "source reached Ready before commit writer completion")
        try require(!observations.receiverStates.contains(.ready("Test iPad Source")),
                    "receiver reached Ready before selection writer completion")
        let preReadyWriteCount = sourceTransport.sent.count
        try require(!source.sendVideo(preflightVideo, keyframe: true),
                    "source video was accepted before Ready")
        try require(sourceTransport.sent.count == preReadyWriteCount,
                    "pre-Ready video added a transport write")
        try require(try sourceTransport.sent.map(frameChannel).filter({ $0 == 1 }).isEmpty,
                    "pre-Ready source writes contained a video channel")

        try receiverTransport.complete(0)
        try require(observations.receiverStates.contains(.ready("Test iPad Source")),
                    "receiver did not reach Ready after canonical commit")
        try require(!observations.sourceStates.contains(.ready("Test Receiver")),
                    "source reached Ready before its commit completion")
        try sourceTransport.complete(1)
        try require(observations.sourceStates.contains(.ready("Test Receiver")),
                    "source did not reach Ready after commit completion")
        try require(!source.sendVideo(preflightVideo, keyframe: true),
                    "source accepted video before VIDEO_CONFIG completion")
        try sourceTransport.deliver(1)
        try sourceTransport.complete(0)
        try sourceTransport.complete(0)

        try require(source.sendVideo(preflightVideo, keyframe: true),
                    "source video was rejected after Ready")
        try require(sourceTransport.pending.count == 1,
                    "source encrypted video write was not created")
        try require(!observations.sourceStates.contains(.streaming("Test Receiver")),
                    "source published streaming before video completion")
        try require(try frameChannel(sourceTransport.pending[0].bytes) == 1,
                    "source video did not use the video channel")
        try sourceTransport.deliver(0)
        guard let received = observations.receiverVideo.first else {
            throw SourceCheckError.failed("encrypted source video did not reach the responder")
        }
        try require(observations.receiverVideo.count == 1
                    && received.payload == preflightVideo
                    && received.keyframe && received.metadataPresent
                    && received.wireVersion == 2
                    && received.sourceFrameID == 1
                    && received.accessUnitSeq == 1
                    && received.streamEpoch == source.streamEpoch
                    && isAnnexB(received.payload),
                    "encrypted source video did not reach the responder")
        let clearMetadata = try IPadCoreABI.encodeVideoAccessUnitMetadata(.init(
            isKeyframe: received.keyframe,
            sourceFrameID: received.sourceFrameID,
            captureTimeMS: received.captureTimeMS,
            accessUnitSeq: received.accessUnitSeq,
            streamEpoch: received.streamEpoch
        ))
        var clearPayload = clearMetadata
        clearPayload.append(received.payload)
        let decoded = try IPadCoreABI.decodeVideoAccessUnit(clearPayload, frameFlags: 1)
        try require(decoded.metadataPresent && decoded.wireVersion == 2
                    && decoded.sourceFrameID == received.sourceFrameID
                    && decoded.accessUnitSeq == received.accessUnitSeq
                    && decoded.streamEpoch == received.streamEpoch
                    && decoded.keyframe && isAnnexB(decoded.payload),
                    "Rust video metadata codec did not round-trip v2")
        try sourceTransport.complete(0)
        try require(observations.sourceStates.contains(.streaming("Test Receiver")),
                    "source did not publish streaming after video completion")
        try require(observations.receiverStates.contains(.streaming("Test iPad Source")),
                    "receiver did not publish streaming after video delivery")

        source.peerMediaRecoveryVersion = 0
        let omittedRequest = try typedRecoveryKeyframeRequest(generation: source.streamEpoch)
        let omittedRequestFrame = try receiver.reducer.sealFrame(
            channel: 0, flags: 0, payload: omittedRequest)
        receiverTransport.send(omittedRequestFrame) { _ in }
        let omittedRequestIndex = receiverTransport.pending.count - 1
        try receiverTransport.deliver(omittedRequestIndex)
        try require(source.state == .streaming("Test Receiver"),
                    "omitted recovery capability terminated the streaming source")
        try require(
            observations.keyframeRequestReasons
                == [UInt32(SC_KEYFRAME_REQUEST_REASON_DECODER_NOT_READY)],
            "omitted-v1 request did not reach the ordinary keyframe effect")
        try receiverTransport.complete(omittedRequestIndex)

        try require(source.sendVideo(preflightVideo, keyframe: true),
                    "source rejected ordinary reliable IDR for an omitted-v1 peer")
        try require(sourceTransport.pending.count == 1,
                    "ordinary reliable IDR did not create one writer operation")
        try require(try frameChannels(sourceTransport.pending[0].bytes) == [1],
                    "omitted-v1 peer received a recovery_anchor")
        let omittedSnapshot = try source.mediaRecovery.snapshot()
        try require(
            omittedSnapshot.state == UInt32(SC_MEDIA_RECOVERY_STATE_ACTIVE),
            "omitted-v1 peer activated ScMediaRecovery"
        )
        try sourceTransport.deliver(0)
        try sourceTransport.complete(0)

        source.peerMediaRecoveryVersion = 1
        let keyframeRequest = try typedRecoveryKeyframeRequest(generation: source.streamEpoch)
        let requestFrame = try receiver.reducer.sealFrame(
            channel: 0, flags: 0, payload: keyframeRequest)
        receiverTransport.send(requestFrame) { _ in }
        let requestIndex = receiverTransport.pending.count - 1
        try receiverTransport.deliver(requestIndex)
        try require(source.state == .streaming("Test Receiver"),
                    "declared-v1 recovery request terminated the streaming source")
        try require(
            observations.keyframeRequestReasons
                == [
                    UInt32(SC_KEYFRAME_REQUEST_REASON_DECODER_NOT_READY),
                    UInt32(SC_KEYFRAME_REQUEST_REASON_DECODER_NOT_READY),
                ],
            "declared-v1 recovery request did not reach the source encoder effect")
        try receiverTransport.complete(requestIndex)

        try require(source.sendVideo(preflightVideo, keyframe: true),
                    "source rejected the requested recovery IDR")
        try require(sourceTransport.pending.count == 1,
                    "recovery anchor and IDR were not one writer transaction")
        try require(try frameChannels(sourceTransport.pending[0].bytes) == [0, 1],
                    "recovery anchor was not immediately adjacent before reliable VIDEO")

        let awaitingLocal = try source.mediaRecovery.snapshot()
        try require(
            awaitingLocal.state == UInt32(SC_MEDIA_RECOVERY_STATE_AWAITING_LOCAL_SUBMISSION),
            "source synthesized LocalSubmitted before combined writer completion"
        )

        try sourceTransport.deliver(0)
        guard let recoveryUnit = observations.receiverVideo.last,
              let expectedFrameID = awaitingLocal.sourceFrameID else {
            throw SourceCheckError.failed("receiver did not receive the recovery IDR")
        }
        try require(
            recoveryUnit.keyframe
                && recoveryUnit.streamEpoch == awaitingLocal.generation
                && UInt64(recoveryUnit.sourceFrameID) == expectedFrameID,
            "receiver replaced the peer recovery identity"
        )

        receiver.receiverDecoderAccepted(
            streamEpoch: recoveryUnit.streamEpoch,
            sourceFrameID: UInt64(recoveryUnit.sourceFrameID),
            keyframe: recoveryUnit.keyframe
        )
        receiver.mediaRecoveryQueue.sync {}
        try require(receiverTransport.pending.count == 1,
                    "native decoder acceptance did not emit anchor_accepted")
        try receiverTransport.deliver(0)
        try receiverTransport.complete(0)

        try sourceTransport.complete(0)
        let awaitingOutput = try source.mediaRecovery.snapshot()
        try require(
            awaitingOutput.state == UInt32(SC_MEDIA_RECOVERY_STATE_AWAITING_ANCHOR_OUTPUT),
            "actual combined write completion did not preserve the output barrier"
        )

        let ordinaryPFrame = Data([0, 0, 0, 1, 0x41, 0x9a])
        try require(source.sendVideo(ordinaryPFrame, keyframe: false),
                    "awaiting anchor_output suppressed the reliable TCP P frame")
        try require(sourceTransport.pending.count == 1,
                    "post-anchor P frame did not enter the ordered TCP writer")
        try require(try frameChannels(sourceTransport.pending[0].bytes) == [1],
                    "post-anchor P frame acquired a second recovery anchor")
        try sourceTransport.deliver(0)
        try sourceTransport.complete(0)
        let stillAwaitingOutput = try source.mediaRecovery.snapshot()
        try require(
            stillAwaitingOutput.state == UInt32(SC_MEDIA_RECOVERY_STATE_AWAITING_ANCHOR_OUTPUT),
            "ordinary P frame bypassed the receiver output barrier"
        )

        receiver.receiverDecoderOutput(
            streamEpoch: recoveryUnit.streamEpoch,
            sourceFrameID: UInt64(recoveryUnit.sourceFrameID),
            keyframe: recoveryUnit.keyframe
        )
        receiver.mediaRecoveryQueue.sync {}
        try require(receiverTransport.pending.count == 1,
                    "native decoder output did not emit anchor_output")
        try receiverTransport.deliver(0)
        try receiverTransport.complete(0)

        let recovered = try source.mediaRecovery.snapshot()
        try require(
            recovered.state == UInt32(SC_MEDIA_RECOVERY_STATE_ACTIVE),
            "matching peer output did not satisfy the canonical recovery barrier"
        )

        try source.executeMediaRecovery(source.mediaRecovery.routeUnavailable())
        let reliableFallback = try source.mediaRecovery.snapshot()
        try require(
            reliableFallback.state == UInt32(SC_MEDIA_RECOVERY_STATE_FALLBACK_RELIABLE)
                && source.state == .streaming("Test Receiver"),
            "reliable fallback terminated the healthy TCP source"
        )

        let fallbackRequest = try typedRecoveryKeyframeRequest(generation: source.streamEpoch)
        let fallbackRequestFrame = try receiver.reducer.sealFrame(
            channel: 0, flags: 0, payload: fallbackRequest)
        receiverTransport.send(fallbackRequestFrame) { _ in }
        let fallbackRequestIndex = receiverTransport.pending.count - 1
        try receiverTransport.deliver(fallbackRequestIndex)
        try require(
            observations.keyframeRequestReasons.count == 3
                && observations.keyframeRequestReasons.last
                    == UInt32(SC_KEYFRAME_REQUEST_REASON_DECODER_NOT_READY),
            "fallback reliable keyframe request did not reach the ordinary encoder effect"
        )
        try receiverTransport.complete(fallbackRequestIndex)

        try require(source.sendVideo(preflightVideo, keyframe: true),
                    "fallback reliable source rejected the requested IDR")
        try require(sourceTransport.pending.count == 1
                    && frameChannels(sourceTransport.pending[0].bytes) == [1],
                    "fallback reliable IDR acquired a recovery anchor")
        try sourceTransport.deliver(0)
        try sourceTransport.complete(0)
        try require(source.state == .streaming("Test Receiver"),
                    "fallback reliable IDR disturbed the streaming session")

        var ping = ScSessionControlWireV1()
        ping.kind = UInt32(SC_SESSION_CONTROL_KIND_PING_V1)
        ping.presence = UInt32(SC_SESSION_CONTROL_FIELD_T0_V1)
        ping.sequence = 9
        ping.t0 = 10
        let plaintextControl = try IPadCoreABI.encodeSessionControl(&ping)
        var plaintextTail = try IPadCoreABI.encodeFrame(
            channel: 0, flags: 0, payload: plaintextControl)
        plaintextTail.append(try IPadCoreABI.encodeFrame(
            channel: 1, flags: 1, payload: preflightVideo))
        let writesBeforeReject = sourceTransport.sent.count
        receiverTransport.inject(plaintextTail)
        try require(source.state == .failed("authenticated frame rejected")
                    || observations.sourceStates.contains(where: {
                        if case .failed = $0 { true } else { false }
                    }), "Core did not reject post-auth plaintext CONTROL/VIDEO")
        try require(sourceTransport.cancelled, "source terminal path did not cancel transport")
        try require(sourceTransport.sent.count == writesBeforeReject,
                    "source sent after plaintext downgrade terminal")
        let cleanup = source.cleanupProbeForTesting
        try require(cleanup.artifactsEmpty && cleanup.pendingMaterialEmpty
                    && cleanup.capabilityClosed && cleanup.timerDisarmed
                    && cleanup.inboundQueueEmpty,
                    "source terminal cleanup probe retained state")
    }

    private static func frameChannels(_ bytes: Data) throws -> [UInt8] {
        let frames = try IPadCanonicalFrameDecoder().push(bytes)
        guard !frames.isEmpty else {
            throw SourceCheckError.failed("linked write contained no canonical frame")
        }
        return frames.map { $0.channel }
    }

    private static func frameChannel(_ bytes: Data) throws -> UInt8 {
        let channels = try frameChannels(bytes)
        guard channels.count == 1, let channel = channels.first else {
            throw SourceCheckError.failed("linked write was not one canonical frame")
        }
        return channel
    }

    private static func typedRecoveryKeyframeRequest(generation: UInt64) throws -> Data {
        var config = ScMediaRecoveryConfigV1()
        config.struct_size = UInt32(MemoryLayout<ScMediaRecoveryConfigV1>.size)
        config.api_version = UInt32(SC_API_VERSION_V1)
        config.barrier = UInt32(SC_MEDIA_RECOVERY_BARRIER_RECEIVER_OUTPUT)
        config.max_attempts = 1
        config.stream_generation = generation
        config.first_recovery_id = 1
        config.first_timer_id = 1
        var runtime: OpaquePointer?
        try require(sc_media_recovery_new_v1(&config, &runtime) == SC_OK && runtime != nil,
                    "typed media recovery runtime was unavailable")
        defer { precondition(sc_media_recovery_free_v1(runtime) == SC_OK) }
        var event = ScMediaRecoveryEventV1()
        event.struct_size = UInt32(MemoryLayout<ScMediaRecoveryEventV1>.size)
        event.api_version = UInt32(SC_API_VERSION_V1)
        event.type = UInt32(SC_MEDIA_RECOVERY_EVENT_LOSS_DETECTED)
        event.generation = generation
        var effects = Array(
            repeating: ScMediaRecoveryEffectV1(), count: Int(SC_MEDIA_RECOVERY_MAX_EFFECTS))
        var count: UInt32 = 0
        let applied = effects.withUnsafeMutableBufferPointer { buffer in
            sc_media_recovery_apply_v1(
                runtime, &event, buffer.baseAddress, UInt32(buffer.count), &count)
        }
        try require(applied == SC_OK && count == 3
                    && effects[0].type == UInt32(SC_MEDIA_RECOVERY_EFFECT_PAUSE_AUXILIARY)
                    && effects[1].type
                        == UInt32(SC_MEDIA_RECOVERY_EFFECT_REQUEST_RELIABLE_ANCHOR)
                    && effects[2].type == UInt32(SC_MEDIA_RECOVERY_EFFECT_ARM_TIMEOUT),
                    "typed media recovery did not request a reliable anchor")

        var request = ScKeyframeRequestWireV1()
        request.struct_size = UInt32(MemoryLayout<ScKeyframeRequestWireV1>.size)
        request.api_version = UInt32(SC_API_VERSION_V1)
        request.reason = UInt32(SC_KEYFRAME_REQUEST_REASON_DECODER_NOT_READY)
        var needed = 0
        try require(sc_keyframe_request_wire_encode_v1(&request, nil, 0, &needed)
                    == SC_BUFFER_TOO_SMALL && needed > 0,
                    "typed keyframe request size query failed")
        var output = Data(count: needed)
        let expected = needed
        let encoded = output.withUnsafeMutableBytes { bytes in
            sc_keyframe_request_wire_encode_v1(
                &request, bytes.bindMemory(to: UInt8.self).baseAddress, bytes.count, &needed)
        }
        try require(encoded == SC_OK && needed == expected,
                    "typed keyframe request encoding failed")
        return output
    }

    private static func framePayload(_ bytes: Data) throws -> Data {
        let frames = try IPadCanonicalFrameDecoder().push(bytes)
        guard frames.count == 1 else {
            throw SourceCheckError.failed("linked write was not one canonical frame")
        }
        return frames[0].payload
    }

    private static func isAnnexB(_ value: Data) -> Bool {
        value.starts(with: Data([0, 0, 0, 1])) || value.starts(with: Data([0, 0, 1]))
    }

    private static func require(_ value: Bool, _ message: String) throws {
        guard value else { throw SourceCheckError.failed(message) }
    }
}
