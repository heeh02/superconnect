import CoreGraphics
import Foundation
import SuperconnectCore
import SuperconnectProducer

protocol MacInputInjecting: AnyObject {
    func inject(_ event: InputEvent)
    func injectText(_ text: String)
    func releaseAll()
}

extension InputInjector: MacInputInjecting {}

/// Thread-safe input driver for one Mac source runtime. View-only and not-yet-granted
/// request-control sessions never construct an OS injector.
final class MacRemoteInputDriver: @unchecked Sendable {
    private let lock = NSLock()
    private let ownership = PortableInputOwnershipRuntime()
    private let makeInjector: (CGDirectDisplayID) -> MacInputInjecting?
    private var injector: MacInputInjecting?
    private var generation: UInt64 = 0
    private var driverOperationID: UInt64 = 0
    private var nextSequence: UInt64 = 1

    init(makeInjector: @escaping (CGDirectDisplayID) -> MacInputInjecting? = { InputInjector(displayID: $0) }) {
        self.makeInjector = makeInjector
    }

    func install(displayID: CGDirectDisplayID, policy: InputPolicy, generation: Int) {
        lock.lock()
        defer { lock.unlock() }
        let requestedGeneration = generation > 0 ? UInt64(generation) : 0
        if policy == .remoteControl,
           requestedGeneration != 0,
           self.generation == requestedGeneration,
           driverOperationID != 0 {
            injector?.releaseAll()
            injector = makeInjector(displayID)
            if injector == nil {
                executeLocked(
                    ownership.apply(.driverFailed(
                        generation: requestedGeneration,
                        driverOperationID: driverOperationID
                    )),
                    displayID: nil,
                    payload: nil
                )
            }
            return
        }
        if self.generation != 0 { releaseOwnershipLocked() }
        guard policy == .remoteControl,
              PortableInputOwnershipRuntime.usesPortableCore,
              requestedGeneration != 0 else { return }
        self.generation = requestedGeneration
        self.nextSequence = 1
        executeLocked(
            ownership.apply(.begin(generation: requestedGeneration)),
            displayID: displayID,
            payload: nil
        )
    }

    func handle(_ data: Data, policy: InputPolicy, generation: Int) {
        guard policy == .remoteControl, let event = InputCodec.decode(data) else { return }
        let kind: PortableInputKind
        switch InputType(rawValue: event.type) {
        case .keyDown?, .keyUp?:
            kind = .key
        default:
            kind = .pointer
        }
        forwardLocked(.event(event), kind: kind, generation: generation)
    }

    func handleText(_ text: String, policy: InputPolicy, generation: Int) {
        guard policy == .remoteControl else { return }
        forwardLocked(.text(text), kind: .key, generation: generation)
    }

    func releaseAll(generation: Int) {
        lock.lock()
        let current = self.generation == UInt64(generation) ? injector : nil
        lock.unlock()
        current?.releaseAll()
    }

    func reset() {
        lock.lock()
        releaseOwnershipLocked()
        lock.unlock()
    }

    private enum Payload {
        case event(InputEvent)
        case text(String)
    }

    private func forwardLocked(_ payload: Payload, kind: PortableInputKind, generation: Int) {
        lock.lock()
        defer { lock.unlock() }
        guard generation > 0,
              self.generation == UInt64(generation),
              injector != nil,
              nextSequence != UInt64.max else { return }
        let sequence = nextSequence
        nextSequence += 1
        executeLocked(
            ownership.apply(.input(
                generation: UInt64(generation),
                sequence: sequence,
                kind: kind
            )),
            displayID: nil,
            payload: (sequence, payload)
        )
    }

    private func releaseOwnershipLocked() {
        guard generation != 0 else {
            injector?.releaseAll()
            injector = nil
            return
        }
        executeLocked(
            ownership.apply(.connectionLost(generation: generation)),
            displayID: nil,
            payload: nil
        )
        injector?.releaseAll()
        injector = nil
        generation = 0
        driverOperationID = 0
        nextSequence = 1
    }

    private func executeLocked(
        _ initialEffects: [PortableInputOwnershipEffect],
        displayID: CGDirectDisplayID?,
        payload: (sequence: UInt64, value: Payload)?
    ) {
        var effects = initialEffects
        var index = 0
        while index < effects.count {
            let effect = effects[index]
            index += 1
            switch effect {
            case .installDriver(let effectGeneration, let driverOperationID):
                guard effectGeneration == generation, let displayID else { continue }
                self.driverOperationID = driverOperationID
                injector = makeInjector(displayID)
                let completion: PortableInputOwnershipEvent = injector == nil
                    ? .driverFailed(generation: effectGeneration, driverOperationID: driverOperationID)
                    : .driverReady(generation: effectGeneration, driverOperationID: driverOperationID)
                effects.append(contentsOf: ownership.apply(completion))
            case .forwardInput(let effectGeneration, let sequence, _):
                guard effectGeneration == generation,
                      let payload,
                      payload.sequence == sequence,
                      let injector else { continue }
                switch payload.value {
                case .event(let event): injector.inject(event)
                case .text(let text): injector.injectText(text)
                }
            case .sendRemoteReset(let effectGeneration, let remoteResetID):
                effects.append(contentsOf: ownership.apply(.resetSendSettled(
                    generation: effectGeneration,
                    remoteResetID: remoteResetID,
                    outcome: .transportUnavailable
                )))
            case .releaseDriver(let effectGeneration, let driverOperationID):
                injector?.releaseAll()
                injector = nil
                self.driverOperationID = 0
                effects.append(contentsOf: ownership.apply(.driverReleased(
                    generation: effectGeneration,
                    driverOperationID: driverOperationID
                )))
            case .ownershipChanged(_, _):
                break
            case .fatal(_, _):
                injector?.releaseAll()
                injector = nil
                driverOperationID = 0
            }
        }
    }
}
