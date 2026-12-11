import Foundation

final class IPadSessionArtifactOwner: @unchecked Sendable {
    enum Slot: Hashable {
        case activeSecret
        case responderChallenge
        case initiatorChallenge
    }

    typealias Wipe = (inout Data) -> Void

    private var artifacts = [UInt64: Data]()
    private var envelopes = [UInt64: IPadEnrollmentEnvelope]()
    private var slots = [Slot: UInt64]()
    private var nextArtifact: UInt64 = 1_000_000
    private let wipe: Wipe

    init(wipe: @escaping Wipe = ipadZeroize) {
        self.wipe = wipe
    }

    deinit {
        clear()
    }

    @discardableResult
    func store(_ value: Data, slot: Slot? = nil) -> UInt64 {
        let identifier = allocate()
        artifacts[identifier] = value
        if let slot { slots[slot] = identifier }
        return identifier
    }

    func replace(_ value: Data, at identifier: UInt64) {
        precondition(identifier != 0)
        if var previous = artifacts.removeValue(forKey: identifier) { wipe(&previous) }
        artifacts[identifier] = value
    }

    func bind(_ slot: Slot, to identifier: UInt64) -> Bool {
        guard artifacts[identifier] != nil else { return false }
        slots[slot] = identifier
        return true
    }

    func artifact(_ identifier: UInt64) -> Data? {
        artifacts[identifier]
    }

    func artifact(_ slot: Slot) -> Data? {
        slots[slot].flatMap { artifacts[$0] }
    }

    @discardableResult
    func storeEnvelope(_ value: IPadEnrollmentEnvelope) -> UInt64 {
        let identifier = allocate()
        envelopes[identifier] = value
        return identifier
    }

    func envelope(_ identifier: UInt64) -> IPadEnrollmentEnvelope? {
        envelopes[identifier]
    }

    func clear() {
        for key in Array(artifacts.keys) {
            if var value = artifacts.removeValue(forKey: key) { wipe(&value) }
        }
        for key in Array(envelopes.keys) {
            if var value = envelopes.removeValue(forKey: key) {
                wipe(&value.sealed)
                wipe(&value.salt)
                wipe(&value.nonce)
            }
        }
        slots.removeAll(keepingCapacity: false)
    }

    var isEmpty: Bool {
        artifacts.isEmpty && envelopes.isEmpty && slots.isEmpty
    }

    private func allocate() -> UInt64 {
        precondition(nextArtifact != UInt64.max)
        defer { nextArtifact += 1 }
        return nextArtifact
    }
}

func ipadZeroize(_ value: inout Data) {
    value.resetBytes(in: value.indices)
}
