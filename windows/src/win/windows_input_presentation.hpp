#pragma once

#include "input/input_ownership_driver.hpp"
#include "presentation/receiver_presentation.hpp"

namespace superconnect {

[[nodiscard]] bool windows_should_reproject_native_input(ReceiverPresentationFact fact) noexcept;

[[nodiscard]] ReceiverPresentationFact windows_input_presentation_fact(
    InputOwnershipState state
) noexcept;

}  // namespace superconnect
