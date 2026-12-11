#include "win/windows_input_presentation.hpp"

namespace superconnect {

bool windows_should_reproject_native_input(ReceiverPresentationFact fact) noexcept {
    return fact == ReceiverPresentationFact::admissionAccepted
        || fact == ReceiverPresentationFact::mediaConfigured
        || fact == ReceiverPresentationFact::mediaProgress;
}

ReceiverPresentationFact windows_input_presentation_fact(
    InputOwnershipState state
) noexcept {
    switch (state) {
    case InputOwnershipState::local:
        return ReceiverPresentationFact::inputLocal;
    case InputOwnershipState::arming:
        return ReceiverPresentationFact::inputArming;
    case InputOwnershipState::remote:
        return ReceiverPresentationFact::inputRemote;
    case InputOwnershipState::releasing:
        return ReceiverPresentationFact::inputReleasing;
    }
    return ReceiverPresentationFact::inputFailed;
}

}  // namespace superconnect
