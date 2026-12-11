import Foundation
import Network

private enum CapabilityCheckError: Error {
    case failed(String)
}

private final class CapabilityLoopback: @unchecked Sendable {
    enum Side { case source, selector }
    struct Pending {
        let bytes: Data
        let completion: @Sendable (Bool) -> Void
        var delivered = false
    }

    var source: IPadCanonicalCapability?
    var selector: IPadCanonicalCapability?
    var pendingSource = [Pending]()
    var pendingSelector = [Pending]()
    var encodedKinds = [UInt8]()

    func send(_ side: Side, _ bytes: Data, completion: @escaping @Sendable (Bool) -> Void) {
        guard decode(bytes) != nil else { fatalError("outbound capability was not Rust wire") }
        switch side {
        case .source: pendingSource.append(.init(bytes: bytes, completion: completion))
        case .selector: pendingSelector.append(.init(bytes: bytes, completion: completion))
        }
    }

    func deliver(_ side: Side, index: Int = 0) throws {
        let bytes: Data
        switch side {
        case .source:
            guard pendingSource.indices.contains(index) else {
                throw CapabilityCheckError.failed("source write missing")
            }
            guard !pendingSource[index].delivered else {
                throw CapabilityCheckError.failed("source write delivered twice")
            }
            pendingSource[index].delivered = true
            bytes = pendingSource[index].bytes
            try selector?.receive(bytes)
        case .selector:
            guard pendingSelector.indices.contains(index) else {
                throw CapabilityCheckError.failed("selector write missing")
            }
            guard !pendingSelector[index].delivered else {
                throw CapabilityCheckError.failed("selector write delivered twice")
            }
            pendingSelector[index].delivered = true
            bytes = pendingSelector[index].bytes
            try source?.receive(bytes)
        }
    }

    func complete(_ side: Side, index: Int = 0, success: Bool = true) throws {
        let pending: Pending
        switch side {
        case .source:
            guard pendingSource.indices.contains(index) else {
                throw CapabilityCheckError.failed("source completion missing")
            }
            pending = pendingSource.remove(at: index)
        case .selector:
            guard pendingSelector.indices.contains(index) else {
                throw CapabilityCheckError.failed("selector completion missing")
            }
            pending = pendingSelector.remove(at: index)
        }
        guard pending.delivered || !success else {
            throw CapabilityCheckError.failed("write completed before delivery")
        }
        pending.completion(success)
    }

    private func decode(_ bytes: Data) -> ScCapabilityEventV1? {
        var value = ScCapabilityEventV1()
        value.struct_size = UInt32(MemoryLayout<ScCapabilityEventV1>.size)
        value.api_version = UInt32(SC_API_VERSION_V1)
        let status = bytes.withUnsafeBytes {
            sc_capability_wire_decode_v1(
                $0.bindMemory(to: UInt8.self).baseAddress, $0.count, &value)
        }
        guard status == SC_OK else { return nil }
        encodedKinds.append(value.event_type)
        return value
    }
}

@main
enum IPadCanonicalCapabilityOffererTransportCheck {
    static func main() throws {
        try checkCapabilityLoopback()
        try checkFailedWriter()
        try checkEndpointAssembly()
        print("ipados_canonical_capability_offerer_transport_ok")
    }

    private static func checkCapabilityLoopback() throws {
        let pipe = CapabilityLoopback()
        var sourceCompleted: Bool?
        var selectorCompleted: Bool?
        let source = IPadCanonicalCapability(
            send: { bytes, completion in pipe.send(.source, bytes, completion: completion) },
            complete: { sourceCompleted = $0 }, mode: .sourceOfferer)
        let selector = IPadCanonicalCapability(
            send: { bytes, completion in pipe.send(.selector, bytes, completion: completion) },
            complete: { selectorCompleted = $0 })
        pipe.source = source; pipe.selector = selector

        try source.start(generation: 55)
        guard pipe.pendingSource.count == 1 else {
            throw CapabilityCheckError.failed("source offer was not written")
        }
        let offer = try decoded(pipe.pendingSource[0].bytes)
        try require(
            offer.event_type == UInt8(SC_CAPABILITY_EVENT_OFFER)
                && offer.offerer_role == UInt8(SC_CAPABILITY_ROLE_HOST)
                && offer.selector_role == UInt8(SC_CAPABILITY_ROLE_RECEIVER)
                && offer.capabilities
                    & (UInt64(1) << UInt64(SC_CAPABILITY_ID_MEDIA_HOST)) != 0,
            "source offer binding was not Host/Receiver"
        )
        try pipe.deliver(.source)
        guard pipe.pendingSelector.count == 1 else {
            throw CapabilityCheckError.failed("selector selection was not written")
        }
        let selection = try decoded(pipe.pendingSelector[0].bytes)
        try require(
            selection.event_type == UInt8(SC_CAPABILITY_EVENT_SELECTION)
                && selection.capabilities == 0
                && selection.offerer_role == UInt8(SC_CAPABILITY_ROLE_HOST)
                && selection.selector_role == UInt8(SC_CAPABILITY_ROLE_RECEIVER),
            "selector selection wire was not canonical"
        )
        try pipe.deliver(.selector)
        guard pipe.pendingSource.count == 2 else {
            throw CapabilityCheckError.failed("source commit was not written")
        }
        let commit = try decoded(pipe.pendingSource[1].bytes)
        try require(
            commit.event_type == UInt8(SC_CAPABILITY_EVENT_COMMIT)
                && commit.capabilities == 0
                && commit.offerer_role == UInt8(SC_CAPABILITY_ROLE_HOST)
                && commit.selector_role == UInt8(SC_CAPABILITY_ROLE_RECEIVER),
            "source commit wire was not canonical"
        )
        try pipe.deliver(.source, index: 1)
        try require(sourceCompleted == nil, "source completed before all writers")
        try require(selectorCompleted == nil, "selector completed before its writer")
        try pipe.complete(.source, index: 1)
        try require(sourceCompleted == nil, "source completed before offer writer")
        try pipe.complete(.source, index: 0)
        try require(sourceCompleted == true, "source did not wait for all writer completions")
        try require(selectorCompleted == nil, "selector completed before selection writer")
        try pipe.complete(.selector)
        try require(selectorCompleted == true, "selector did not wait for selection completion")
        try require(pipe.encodedKinds == [
            UInt8(SC_CAPABILITY_EVENT_OFFER),
            UInt8(SC_CAPABILITY_EVENT_SELECTION),
            UInt8(SC_CAPABILITY_EVENT_COMMIT),
        ], "outbound capability wire was not decoded exactly once")
    }

    private static func checkFailedWriter() throws {
        let pipe = CapabilityLoopback()
        var completed: Bool?
        let source = IPadCanonicalCapability(
            send: { bytes, completion in pipe.send(.source, bytes, completion: completion) },
            complete: { completed = $0 }, mode: .sourceOfferer)
        try source.start(generation: 56)
        try pipe.complete(.source, success: false)
        try require(completed == false, "failed capability writer did not fail")
    }

    private static func checkEndpointAssembly() throws {
        let endpoint = NWEndpoint.service(
            name: "fixture", type: "_superconnect._tcp", domain: "local.", interface: nil)
        let bonjourTransport = IPadLocalNetworkTransport(endpoint: endpoint)
        bonjourTransport.cancel()
        let manualTransport = IPadLocalNetworkTransport(
            host: NWEndpoint.Host("127.0.0.1"), port: NWEndpoint.Port(rawValue: 45_678)!)
        manualTransport.cancel()
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent()
        let source = try String(
            contentsOfFile: root.appendingPathComponent(
                "Sources/SuperconnectIPadAdapter/IPadLocalNetworkTransport.swift").path,
            encoding: .utf8)
        try require(source.contains("NWConnection(to: endpoint, using: parameters)"),
                    "endpoint transport does not own NWConnection dial-out")
        try require(source.contains(".contentProcessed"),
                    "transport send completion is not contentProcessed")
        try require(!source.contains("TXT") && !source.contains("metadata"),
                    "transport trusted Bonjour metadata")
    }

    private static func decoded(_ bytes: Data) throws -> ScCapabilityEventV1 {
        var value = ScCapabilityEventV1()
        value.struct_size = UInt32(MemoryLayout<ScCapabilityEventV1>.size)
        value.api_version = UInt32(SC_API_VERSION_V1)
        let status = bytes.withUnsafeBytes {
            sc_capability_wire_decode_v1(
                $0.bindMemory(to: UInt8.self).baseAddress, $0.count, &value)
        }
        guard status == SC_OK else { throw CapabilityCheckError.failed("Rust wire decode failed") }
        return value
    }

    private static func require(_ value: Bool, _ message: String) throws {
        guard value else { throw CapabilityCheckError.failed(message) }
    }
}
