import Foundation
import SuperconnectCore
@testable import SuperconnectPrivateReverseSink

@MainActor
final class MacSourcePrivateReceiverTcpHarness {
    typealias MediaFactoryBuilder = MacSourcePrivateReceiverLoopbackHarness.MediaFactoryBuilder

    let journal = LoopbackReceiverJournal()
    let media: MacSourcePrivateReceiverMediaProbe
    let runtime: MacPrivateReceiverConnectionRuntime
    private let listenerPort: LoopbackValueBox<UInt16>
    private let sourceSecrets: InMemoryPairSecretStore

    init(mediaFactoryBuilder: MediaFactoryBuilder? = nil) throws {
        media = MacSourcePrivateReceiverMediaProbe(factoryBuilder: mediaFactoryBuilder)
        let sharedSecret = Data(repeating: 0x5a, count: 32)
        let receiverSecrets = InMemoryPairSecretStore()
        sourceSecrets = InMemoryPairSecretStore()
        precondition(receiverSecrets.storeIfAbsent(sharedSecret, for: "mac-source") == .inserted)
        precondition(sourceSecrets.storeIfAbsent(
            sharedSecret,
            for: "mac-private-receiver"
        ) == .inserted)
        let receiverIntent = CollaborationIntentDraft(
            localRole: .sink,
            sourceTopology: .mirror,
            sinkPresentation: .windowed,
            inputPolicy: .viewOnly,
            transportPreference: .reliable,
            topology: .direct
        )
        let dependencies = try MacPrivateReceiverDependencyFactory.make(
            configuration: .init(capability: .init(
                localRole: .receiver,
                desiredPeerRole: .host,
                projection: .mirror,
                authorizedCapabilities: .minimum(
                    localRole: .receiver,
                    projection: .mirror
                ).union([.projectionExtend]),
                collaborationIntent: receiverIntent,
                intentProductProfile: .init(exact: .init(receiverIntent))
            )),
            pairSecretStore: receiverSecrets,
            approval: { _, completion in completion(.success(false)) }
        )
        let listenerPort = LoopbackValueBox<UInt16>()
        self.listenerPort = listenerPort
        runtime = try MacPrivateReceiverConnectionRuntime(
            configuration: .init(
                transport: try .init(
                    wired: .init(port: 0, networkScope: .allInterfaces),
                    wireless: nil,
                    maximumPendingClients: 2,
                    retryDelaysMs: [5]
                ),
                firstSessionGeneration: PortableSessionGeneration(rawValue: 200)!,
                firstOperationID: PortableSessionOperationID(rawValue: 2_000)!,
                localEnrollmentKey: PortableSessionArtifactID(rawValue: 3_000)!,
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
                MacSourcePrivateReceiverObservingSocketDriver(
                    queue: queue,
                    listenerPort: listenerPort
                )
            },
            transportTimerDriverFactory: DispatchReceiverTransportTimerDriver.init(queue:)
        )
        runtime.start()
    }

    func connectSource() async throws -> MacSourcePrivateReceiverEndpoint {
        try await eventually("production TCP listener did not reach listening") {
            journal.actions.contains { action in
                guard case .connection(.listener(.listening)) = action else { return false }
                return listenerPort.value != nil && listenerPort.value != 0
            }
        }
        guard let port = listenerPort.value, port != 0 else {
            throw MacSourcePrivateReceiverLoopbackError.missingSocketDriver
        }
        let transport = MacSourcePrivateReceiverObservedTcpTransport(
            host: "127.0.0.1",
            port: port
        )
        let endpoint = try MacSourcePrivateReceiverEndpoint(
            context: .init(
                owner: .init(rawValue: 1)!,
                wireGeneration: .init(rawValue: 1)!,
                sessionGeneration: .init(rawValue: 200)!
            ),
            transport: transport,
            secretStore: sourceSecrets
        )
        endpoint.start()
        try await eventually("production TCP source/responder did not both reach Ready") {
            endpoint.sourceReady.current == 1
                && readyCount(for: endpoint.context) == 1
        }
        return endpoint
    }

    func eventually(_ description: String, predicate: () -> Bool) async throws {
        for _ in 0 ..< 1_000 {
            settle()
            if predicate() { return }
            try await Task.sleep(nanoseconds: 2_000_000)
        }
        throw MacSourcePrivateReceiverLoopbackError.timedOut(description)
    }

    func settle() {
        for _ in 0 ..< 8 {
            runtime.waitUntilIdleForTesting()
            media.consume(journal)
        }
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

    func stop() { runtime.stop() }
}

final class MacSourcePrivateReceiverObservingSocketDriver: ReceiverTransportSocketDriving {
    private let driver: NWReceiverTransportSocketDriver
    private let listenerPort: LoopbackValueBox<UInt16>

    init(queue: DispatchQueue, listenerPort: LoopbackValueBox<UInt16>) {
        driver = NWReceiverTransportSocketDriver(queue: queue)
        self.listenerPort = listenerPort
    }

    func startListener(
        _ request: ReceiverTransportListenerRequest,
        callbacks: ReceiverTransportListenerCallbacks
    ) {
        driver.startListener(
            request,
            callbacks: .init(
                ready: { [listenerPort] request, port in
                    listenerPort.set(port)
                    callbacks.ready(request, port)
                },
                failed: callbacks.failed,
                accepted: callbacks.accepted
            )
        )
    }

    func stopListener(route: MacReceiverTransportRoute, attemptID: PortableListenerAttemptID) {
        driver.stopListener(route: route, attemptID: attemptID)
    }

    func stopAll() { driver.stopAll() }
}

final class MacSourcePrivateReceiverObservedTcpTransport: Transport {
    private let underlying: TcpTransport
    private let lock = NSLock()
    private var sentRecordsStorage = [Data]()

    init(host: String, port: UInt16) {
        underlying = TcpTransport(host: host, port: port)
    }

    var onReceive: ((Data) -> Void)? {
        get { underlying.onReceive }
        set { underlying.onReceive = newValue }
    }

    var onStateChange: ((TransportState) -> Void)? {
        get { underlying.onStateChange }
        set { underlying.onStateChange = newValue }
    }

    var sentRecords: [Data] {
        lock.lock()
        defer { lock.unlock() }
        return sentRecordsStorage
    }

    func start() { underlying.start() }
    func send(_ data: Data) { underlying.send(data) }
    func send(_ data: Data, completion: (() -> Void)?) {
        underlying.send(data, completion: completion)
    }
    func send(parts: [Data], completion: (() -> Void)?) {
        underlying.send(parts: parts, completion: completion)
    }

    func sendLogicalMessage(
        parts: [Data],
        localCompletion: ((TransportLocalSendOutcome) -> Void)?
    ) {
        let record = parts.reduce(into: Data()) { $0.append($1) }
        lock.lock()
        sentRecordsStorage.append(record)
        lock.unlock()
        underlying.sendLogicalMessage(parts: parts, localCompletion: localCompletion)
    }

    func stop() { underlying.stop() }
}
