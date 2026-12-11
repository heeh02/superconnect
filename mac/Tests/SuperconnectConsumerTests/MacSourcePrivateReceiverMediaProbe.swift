import Foundation
import SuperconnectCore
@testable import SuperconnectPrivateReverseSink

@MainActor
final class MacSourcePrivateReceiverMediaProbe {
    typealias FactoryBuilder = @MainActor (
        _ context: MacPrivateSessionControlWireContext
    ) -> MacPrivateReceiverMediaRuntimeFactory

    private final class Entry {
        let context: MacPrivateSessionControlWireContext
        let control: MacPrivateReceiverMediaControlDriver
        let owner: MacPrivateReceiverMediaOwnerRuntime
        let track: LoopbackMediaTrack

        init(
            context: MacPrivateSessionControlWireContext,
            control: MacPrivateReceiverMediaControlDriver,
            owner: MacPrivateReceiverMediaOwnerRuntime,
            track: LoopbackMediaTrack
        ) {
            self.context = context
            self.control = control
            self.owner = owner
            self.track = track
        }
    }

    private var cursor = 0
    private var active = [MacReceiverTransportOwnerID: Entry]()
    private var retired = [MacPrivateSessionControlWireContext: Entry]()
    private(set) var outcomes = [MacPrivateReceiverMediaOwnerOutcome]()
    private(set) var controlFailures = [MacPrivateReceiverMediaControlFailure]()

    private let factoryBuilder: FactoryBuilder?

    init(factoryBuilder: FactoryBuilder? = nil) {
        self.factoryBuilder = factoryBuilder
    }

    func consume(_ journal: LoopbackReceiverJournal) {
        let actions = journal.actions
        guard cursor < actions.count else { return }
        for action in actions[cursor...] { apply(action) }
        cursor = actions.count
    }

    func submitCount(for context: MacPrivateSessionControlWireContext) -> Int {
        entry(for: context)?.track.submissionCount ?? 0
    }

    func submittedSourceFrameIDs(
        for context: MacPrivateSessionControlWireContext
    ) -> [UInt64] {
        entry(for: context)?.track.sourceFrameIDs ?? []
    }

    func decoderGenerations(for context: MacPrivateSessionControlWireContext) -> [UInt64] {
        entry(for: context)?.track.decoderGenerations ?? []
    }

    private func apply(_ action: LoopbackReceiverAction) {
        switch action {
        case .connection(.ownerOpened(let context)):
            open(context)
        case .connection(.ownerReleased(let context, _)):
            retire(context)
        case .connection:
            break
        case .control(let value):
            guard let entry = current(value.context) else { return }
            let frame = MacReceiverWireFrame.control(flags: value.flags, payload: value.payload)
            switch entry.control.receive(frame) {
            case .success(let event): outcomes.append(entry.owner.receive(event))
            case .failure(let failure): controlFailures.append(failure)
            }
        case .frame(let value):
            guard let entry = current(value.context) else { return }
            outcomes.append(entry.owner.receive(value))
        }
    }

    private func open(_ context: MacPrivateSessionControlWireContext) {
        guard active[context.owner] == nil else { return }
        let track = LoopbackMediaTrack()
        let factory = factoryBuilder?(context) ?? MacPrivateReceiverMediaRuntimeFactory {
            _, generation, _ in
            let runtime = LoopbackMediaRuntime(generation: generation)
            track.runtimes.append(runtime)
            return runtime
        }
        active[context.owner] = Entry(
            context: context,
            control: .init(context: context),
            owner: .init(
                context: context,
                firstDecoderGeneration: MacPrivateReceiverDecoderGeneration(
                    rawValue: context.sessionGeneration.rawValue
                )!,
                factory: factory,
                nowUS: { 10_000 }
            ),
            track: track
        )
    }

    private func retire(_ context: MacPrivateSessionControlWireContext) {
        guard let entry = current(context) else { return }
        active[context.owner] = nil
        entry.control.release()
        entry.owner.release()
        retired[context] = entry
    }

    private func current(_ context: MacPrivateSessionControlWireContext) -> Entry? {
        guard let entry = active[context.owner], entry.context == context else { return nil }
        return entry
    }

    private func entry(for context: MacPrivateSessionControlWireContext) -> Entry? {
        current(context) ?? retired[context]
    }
}

@MainActor
private final class LoopbackMediaTrack {
    var runtimes = [LoopbackMediaRuntime]()
    var submissionCount: Int { runtimes.reduce(0) { $0 + $1.sourceFrameIDs.count } }
    var sourceFrameIDs: [UInt64] { runtimes.flatMap(\.sourceFrameIDs) }
    var decoderGenerations: [UInt64] { runtimes.map(\.generation) }
}

@MainActor
private final class LoopbackMediaRuntime: MacPrivateReceiverMediaRuntimeDriving {
    var generation: UInt64
    var sourceFrameIDs = [UInt64]()

    init(generation: UInt64) {
        self.generation = generation
    }

    func submitFromMediaOwner(
        _ accessUnit: EncodedVideoAccessUnit,
        receiverCompletedAtUS: UInt64
    ) throws -> VideoDecoderSubmitResult {
        sourceFrameIDs.append(accessUnit.identity.sourceFrameID)
        return .accepted(accessUnit.identity)
    }

    func resetFromMediaOwner(generation: UInt64, observedAtUS: UInt64) throws {
        self.generation = generation
    }
}
