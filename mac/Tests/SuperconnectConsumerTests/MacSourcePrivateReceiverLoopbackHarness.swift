import Foundation
import SuperconnectCore
@testable import SuperconnectPrivateReverseSink

enum MacSourcePrivateReceiverLoopbackError: Error {
    case timedOut(String)
    case missingContext
    case missingSnapshot
    case missingSocketDriver
}

private enum MacSourcePrivateReceiverViewOnlyContract {
    static let sourceIntent = CollaborationIntentDraft(
        localRole: .source,
        sourceTopology: .mirror,
        sinkPresentation: .windowed,
        inputPolicy: .viewOnly,
        transportPreference: .reliable,
        topology: .direct
    )
    static let receiverIntent = CollaborationIntentDraft(
        localRole: .sink,
        sourceTopology: .mirror,
        sinkPresentation: .windowed,
        inputPolicy: .viewOnly,
        transportPreference: .reliable,
        topology: .direct
    )
}

final class MacSourcePrivateReceiverEndpoint {
    let context: MacPrivateSessionControlWireContext
    let memoryLink: OrderedMemoryDuplex?
    let transport: any Transport
    let session: Session
    let ledger: LoopbackEncodedRecordLedger
    let sourceReady = LoopbackCount()
    let sourceErrors = LoopbackMessages()
    let sourceLogs = LoopbackMessages()
    private let sourceInjector: ((Data) -> Void)?

    init(
        context: MacPrivateSessionControlWireContext,
        transport: any Transport,
        memoryLink: OrderedMemoryDuplex? = nil,
        sourceInjector: ((Data) -> Void)? = nil,
        secretStore: any PairSecretStore
    ) throws {
        self.context = context
        self.memoryLink = memoryLink
        self.transport = transport
        self.sourceInjector = sourceInjector
        ledger = try LoopbackEncodedRecordLedger(generation: context.sessionGeneration.rawValue)
        session = Session(
            transport: transport,
            role: "mac",
            localIdentity: try PortableSessionIdentity("mac-source"),
            secretStore: secretStore,
            supportedMediaRoles: [.source],
            desiredMediaRole: .source,
            projectionMode: .mirror,
            udpVideoVersion: 0,
            authorizedCapabilities: .minimum(localRole: .source, projection: .mirror),
            capabilityIntentProductProfile: .init(exact: .init(
                MacSourcePrivateReceiverViewOnlyContract.sourceIntent
            )),
            collaborationIntent: MacSourcePrivateReceiverViewOnlyContract.sourceIntent
        )
        session.peerIsLoopback = false
        session.onConnected = { [sourceReady] in sourceReady.increment() }
        session.onError = { [sourceErrors] in sourceErrors.append($0) }
        session.onLog = { [sourceLogs] in sourceLogs.append($0) }
    }

    func start() { session.start() }

    func sendVideoConfiguration(
        codec: String,
        lowLatency: Bool,
        refreshRate: Int,
        width: Int = 1_920,
        height: Int = 1_080
    ) {
        session.sendVideoConfig(
            width: width,
            height: height,
            codec: codec,
            hdr: "off",
            lowLatency: lowLatency,
            refreshRate: refreshRate
        )
    }

    func sendVideo(
        wireVersion: UInt8,
        sourceFrameID: UInt32,
        captureTimeMs: UInt32,
        accessUnitSequence: UInt32,
        streamEpoch: UInt64,
        anchor: Bool,
        accessUnit: Data
    ) throws -> LoopbackLocalOutcomeRecorder {
        let metadata = VideoFrameMeta.encode(.init(
            isSynthetic: false,
            isKeyframe: anchor,
            sourceFrameID: sourceFrameID,
            captureTimeMs: captureTimeMs,
            accessUnitSeq: accessUnitSequence,
            streamEpoch: streamEpoch
        ), wireVersion: wireVersion)
        guard let record = session.framedPayload(
            channel: .video,
            flags: anchor ? .keyframe : [],
            payload: metadata + accessUnit
        ) else {
            throw MacSourcePrivateReceiverLoopbackError.timedOut(
                "source could not seal SC-RECORD-v1 video"
            )
        }
        let outcome = LoopbackLocalOutcomeRecorder()
        let ticket = try ledger.record(
            sourceFrameID: UInt64(sourceFrameID),
            encodedBytes: metadata.count + accessUnit.count,
            encodedAt: UInt64(captureTimeMs)
        )
        transport.sendLogicalMessage(parts: [record]) {
            [outcome, ledger] value in
            ledger.settle(ticket, outcome: value)
            outcome.append(value)
        }
        return outcome
    }

    func sealedVideoFrame(
        wireVersion: UInt8,
        sourceFrameID: UInt32,
        captureTimeMs: UInt32,
        accessUnitSequence: UInt32,
        streamEpoch: UInt64,
        anchor: Bool,
        accessUnit: Data
    ) throws -> Data {
        let metadata = VideoFrameMeta.encode(.init(
            isSynthetic: false,
            isKeyframe: anchor,
            sourceFrameID: sourceFrameID,
            captureTimeMs: captureTimeMs,
            accessUnitSeq: accessUnitSequence,
            streamEpoch: streamEpoch
        ), wireVersion: wireVersion)
        guard let record = session.framedPayload(
            channel: .video,
            flags: anchor ? .keyframe : [],
            payload: metadata + accessUnit
        ) else {
            throw MacSourcePrivateReceiverLoopbackError.timedOut(
                "source could not seal SC-RECORD-v1 video"
            )
        }
        return record
    }

    func injectFromSource(_ bytes: Data) {
        guard let sourceInjector else {
            preconditionFailure("source injection is unavailable for a network transport")
        }
        sourceInjector(bytes)
    }
}

@MainActor
final class MacSourcePrivateReceiverLoopbackHarness {
    typealias MediaFactoryBuilder = @MainActor (
        _ context: MacPrivateSessionControlWireContext
    ) -> MacPrivateReceiverMediaRuntimeFactory

    let journal = LoopbackReceiverJournal()
    let media: MacSourcePrivateReceiverMediaProbe
    let runtime: MacPrivateReceiverConnectionRuntime
    let sockets: LoopbackReceiverSocketDriver
    private let sourceSecrets: InMemoryPairSecretStore
    private(set) var links = [OrderedMemoryDuplex]()

    init(mediaFactoryBuilder: MediaFactoryBuilder? = nil) throws {
        media = MacSourcePrivateReceiverMediaProbe(
            factoryBuilder: mediaFactoryBuilder
        )
        let sharedSecret = Data(repeating: 0x5a, count: 32)
        let receiverSecrets = InMemoryPairSecretStore()
        sourceSecrets = InMemoryPairSecretStore()
        precondition(receiverSecrets.storeIfAbsent(sharedSecret, for: "mac-source") == .inserted)
        precondition(sourceSecrets.storeIfAbsent(
            sharedSecret,
            for: "mac-private-receiver"
        ) == .inserted)
        let dependencies = try MacPrivateReceiverDependencyFactory.make(
            configuration: .init(capability: .init(
                localRole: .receiver,
                desiredPeerRole: .host,
                projection: .mirror,
                authorizedCapabilities: .minimum(
                    localRole: .receiver,
                    projection: .mirror
                ).union([.projectionExtend]),
                collaborationIntent: MacSourcePrivateReceiverViewOnlyContract.receiverIntent,
                intentProductProfile: .init(exact: .init(
                    MacSourcePrivateReceiverViewOnlyContract.receiverIntent
                ))
            )),
            pairSecretStore: receiverSecrets,
            approval: { _, completion in completion(.success(false)) }
        )
        var socketDriver: LoopbackReceiverSocketDriver?
        runtime = try MacPrivateReceiverConnectionRuntime(
            configuration: .init(
                transport: try .init(
                    wired: .init(port: 0, networkScope: .allInterfaces),
                    wireless: nil,
                    maximumPendingClients: 2,
                    retryDelaysMs: [5]
                ),
                firstSessionGeneration: PortableSessionGeneration(rawValue: 100)!,
                firstOperationID: PortableSessionOperationID(rawValue: 1_000)!,
                localEnrollmentKey: PortableSessionArtifactID(rawValue: 2_000)!,
                origin: .mutualAuthenticationRequired,
                mediaRole: .receiver,
                localIdentity: try PortableSessionIdentity("mac-private-receiver")
            ),
            dependencies: dependencies,
            callbacks: .init(
                onEvent: { [journal] in journal.append(.connection($0)) },
                onAdmittedFrame: { [journal] in journal.append(.frame($0)) },
                onPostReadyControl: { [journal] in journal.append(.control($0)) }
            ),
            socketDriverFactory: { queue in
                let driver = LoopbackReceiverSocketDriver(queue: queue)
                socketDriver = driver
                return driver
            },
            transportTimerDriverFactory: LoopbackReceiverTimerDriver.init(queue:)
        )
        guard let socketDriver else {
            throw MacSourcePrivateReceiverLoopbackError.missingSocketDriver
        }
        sockets = socketDriver
        runtime.start()
        runtime.waitUntilIdleForTesting()
        sockets.reportReady(route: .wired)
        runtime.waitUntilIdleForTesting()
        media.consume(journal)
    }

    func connectSource() async throws -> MacSourcePrivateReceiverEndpoint {
        let endpoint = try await prepareSource()
        endpoint.start()
        try await waitUntilReady(endpoint)
        return endpoint
    }

    func prepareSource() async throws -> MacSourcePrivateReceiverEndpoint {
        let before = openedContexts.count
        let link = OrderedMemoryDuplex()
        let transport = LoopbackSourceTransport(link: link)
        let socket = sockets.accept(route: .wired, link: link)
        links.append(link)
        try await eventually("receiver owner did not open") { self.openedContexts.count > before }
        guard let context = openedContexts.last else {
            throw MacSourcePrivateReceiverLoopbackError.missingContext
        }
        let endpoint = try MacSourcePrivateReceiverEndpoint(
            context: context,
            transport: transport,
            memoryLink: link,
            sourceInjector: { [weak socket] bytes in socket?.injectFromSource(bytes) },
            secretStore: sourceSecrets
        )
        return endpoint
    }

    func waitUntilReady(_ endpoint: MacSourcePrivateReceiverEndpoint) async throws {
        do {
            try await eventually("source/responder did not both reach Ready") {
                endpoint.sourceReady.current == 1
                    && self.readyCount(for: endpoint.context) == 1
            }
        } catch {
            print("loopback source logs=\(endpoint.sourceLogs.values)")
            print("loopback source errors=\(endpoint.sourceErrors.values)")
            print("loopback receiver actions=\(journal.actions)")
            print("loopback terminals=\(endpoint.memoryLink?.terminals ?? [])")
            throw error
        }
    }

    func acceptRawOwner() async throws
        -> (socket: LoopbackReceiverSocket, context: MacPrivateSessionControlWireContext) {
        let before = openedContexts.count
        let socket = sockets.accept(route: .wired)
        try await eventually("raw pending owner did not open") { self.openedContexts.count > before }
        guard let context = openedContexts.last else {
            throw MacSourcePrivateReceiverLoopbackError.missingContext
        }
        return (socket, context)
    }

    func settle() {
        for _ in 0..<8 {
            for link in links { link.waitUntilIdle() }
            runtime.waitUntilIdleForTesting()
            media.consume(journal)
        }
    }

    func eventually(
        _ description: String,
        predicate: () -> Bool
    ) async throws {
        for _ in 0..<200 {
            settle()
            if predicate() { return }
            try await Task.sleep(nanoseconds: 2_000_000)
        }
        throw MacSourcePrivateReceiverLoopbackError.timedOut(description)
    }

    func snapshot() throws -> MacPrivateReceiverConnectionSnapshot {
        let box = LoopbackValueBox<MacPrivateReceiverConnectionSnapshot>()
        runtime.snapshot { box.set($0) }
        settle()
        guard let value = box.value else {
            throw MacSourcePrivateReceiverLoopbackError.missingSnapshot
        }
        return value
    }

    func readyCount(for context: MacPrivateSessionControlWireContext) -> Int {
        journal.actions.filter {
            guard case .connection(.sessionReady(let value)) = $0 else { return false }
            return value == context
        }.count
    }

    func releaseCount(for context: MacPrivateSessionControlWireContext) -> Int {
        journal.actions.filter {
            guard case .connection(.ownerReleased(let value, _)) = $0 else { return false }
            return value == context
        }.count
    }

    var openedContexts: [MacPrivateSessionControlWireContext] {
        journal.actions.compactMap {
            guard case .connection(.ownerOpened(let context)) = $0 else { return nil }
            return context
        }
    }
}
