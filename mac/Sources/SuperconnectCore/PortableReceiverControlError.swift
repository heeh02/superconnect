public enum PortableReceiverControlError: Error, Equatable, Sendable {
    case coreUnavailable
    case abiVersionMismatch
    case invalidConfiguration
    case invalidEvent
    case coreFailure(Int32)
    case effectCapacityExceeded(required: Int)
    case malformedEffect
    case malformedSnapshot
}
