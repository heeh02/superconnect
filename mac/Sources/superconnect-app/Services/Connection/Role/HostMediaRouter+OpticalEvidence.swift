import Foundation
import SuperconnectProducer

extension HostMediaRouter {
    struct OpticalConfigurationClaim {
        let accepted: Bool
        let configuration: OpticalWatermarkSessionConfiguration?
    }

    func claimOpticalConfiguration(
        for context: HostMediaSessionContext
    ) -> OpticalConfigurationClaim {
        do {
            return OpticalConfigurationClaim(
                accepted: true,
                configuration: try context.opticalEvidenceSessionLease?
                    .takeProducerConfiguration(hostConnectionGeneration: context.generation)
            )
        } catch {
            hooks?.diag("optical evidence Producer claim rejected: \(error)")
            hooks?.opticalEvidenceTerminal("producer-claim")
            return OpticalConfigurationClaim(accepted: false, configuration: nil)
        }
    }

    @discardableResult
    func terminateOpticalEvidenceIfNeeded(
        context: HostMediaSessionContext,
        transition: MacOpticalEvidenceDisallowedTransition,
        reason: String
    ) -> Bool {
        guard let lease = context.opticalEvidenceSessionLease else { return false }
        _ = lease.terminateForDisallowedTransition(transition)
        hooks?.opticalEvidenceTerminal(reason)
        return true
    }

    func rejectOpticalDowngradeIfNeeded() -> Bool {
        guard let context = currentContext else { return false }
        return terminateOpticalEvidenceIfNeeded(
            context: context,
            transition: .udpDowngrade,
            reason: "udp-downgrade"
        )
    }
}
