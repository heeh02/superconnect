import Foundation

@main
enum IPadSourceAppCompositionCheck {
    static func main() {
        for tapped in [false, true] {
            for selected in [false, true] {
                for started in [false, true] {
                    let allowed = IPadSourceEntryPolicy.allowsCapture(
                        userDidTapSourceEntry: tapped, hasEndpoint: selected, alreadyStarted: started
                    )
                    precondition(allowed == (tapped && selected && !started))
                }
            }
        }
        func receiver(_ session: Bool, _ frame: Bool, _ fullscreen: Bool) -> IPadReceiverGUIState {
            IPadGUIProjection.receiver(
                hasSession: session, hasDecodedFrame: frame, fullscreen: fullscreen
            )
        }
        precondition(receiver(false, false, false) == .disconnected)
        precondition(receiver(true, false, false) == .connecting)
        precondition(receiver(true, true, false) == .preview)
        precondition(receiver(true, true, true) == .presenting)
        precondition(IPadGUIProjection.receiver(
            hasSession: true, hasDecodedFrame: true, fullscreen: true, recovering: true
        ) == .recovering)
        precondition(IPadGUIProjection.receiver(
            hasSession: true, hasDecodedFrame: true, fullscreen: true, recovering: true, terminal: true
        ) == .terminal)
        print("ipados_source_app_composition_ok")
    }
}
