import Foundation

private enum ConfigurationCheckError: Error {
    case failed(String)
}

@main
enum IPadCanonicalSecureConnectionConfigurationCheck {
    static func main() throws {
        try IPadCoreABI.validate()

        let receiver = try IPadCanonicalSecureConnection(
            generation: 701,
            localIdentity: "receiver"
        )
        let source = try IPadCanonicalSecureConnection(
            generation: 702,
            localIdentity: "source",
            side: UInt32(SC_SESSION_SIDE_INITIATOR),
            mediaRole: UInt32(SC_SESSION_MEDIA_ROLE_HOST)
        )

        let receiverSnapshot = try receiver.snapshot()
        let sourceSnapshot = try source.snapshot()
        try require(
            receiverSnapshot.session_phase == UInt32(SC_SESSION_PHASE_IDLE)
                && receiver.side == UInt32(SC_SESSION_SIDE_RESPONDER)
                && receiver.mediaRole == UInt32(SC_SESSION_MEDIA_ROLE_RECEIVER),
            "default receiver configuration changed"
        )
        try require(
            sourceSnapshot.session_phase == UInt32(SC_SESSION_PHASE_IDLE)
                && source.side == UInt32(SC_SESSION_SIDE_INITIATOR)
                && source.mediaRole == UInt32(SC_SESSION_MEDIA_ROLE_HOST),
            "explicit source configuration was not retained"
        )

        let receiverStart = try receiver.apply(type: UInt32(SC_SESSION_EVENT_START))
        guard receiverStart.count == 2,
              case .session(let receiverOpen) = receiverStart[0],
              receiverOpen.type == UInt32(SC_SESSION_EFFECT_OPEN_TRANSPORT),
              case .session(let receiverTimer) = receiverStart[1],
              receiverTimer.type == UInt32(SC_SESSION_EFFECT_ARM_HANDSHAKE_TIMER) else {
            throw ConfigurationCheckError.failed("default receiver start trace changed")
        }
        let receiverOpened = try receiver.apply(type: UInt32(SC_SESSION_EVENT_TRANSPORT_OPENED)) {
            IPadCanonicalSession.setOperation(receiverOpen.operation, in: &$0)
        }
        try require(receiverOpened.isEmpty, "default responder emitted initiator hello")
        try require(
            try receiver.snapshot().session_phase == UInt32(SC_SESSION_PHASE_HELLO),
            "default responder did not enter Hello"
        )

        let sourceStart = try source.apply(type: UInt32(SC_SESSION_EVENT_START))
        guard sourceStart.count == 2,
              case .session(let sourceOpen) = sourceStart[0],
              sourceOpen.type == UInt32(SC_SESSION_EFFECT_OPEN_TRANSPORT),
              case .session(let sourceTimer) = sourceStart[1],
              sourceTimer.type == UInt32(SC_SESSION_EFFECT_ARM_HANDSHAKE_TIMER) else {
            throw ConfigurationCheckError.failed("source start trace missing transport")
        }
        let sourceOpened = try source.apply(type: UInt32(SC_SESSION_EVENT_TRANSPORT_OPENED)) {
            IPadCanonicalSession.setOperation(sourceOpen.operation, in: &$0)
        }
        guard sourceOpened.count == 1,
              case .session(let hello) = sourceOpened[0],
              hello.type == UInt32(SC_SESSION_EFFECT_SEND_HELLO),
              hello.operation == 0,
              hello.mediaRole == UInt8(SC_SESSION_MEDIA_ROLE_HOST) else {
            throw ConfigurationCheckError.failed("source initiator hello trace missing")
        }
        try require(
            try source.snapshot().session_phase == UInt32(SC_SESSION_PHASE_HELLO),
            "source initiator did not enter Hello"
        )
        print("ipados_canonical_secure_connection_configuration_ok")
    }

    private static func require(_ value: Bool, _ message: String) throws {
        guard value else { throw ConfigurationCheckError.failed(message) }
    }
}
