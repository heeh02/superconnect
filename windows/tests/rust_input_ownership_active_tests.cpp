#include "input/input_ownership_driver.hpp"

#include <cstdlib>
#include <iostream>
#include <string>
#include <string_view>
#include <vector>

namespace {

using superconnect::InputOwnershipDriver;
using superconnect::InputOwnershipDriverCallbacks;
using superconnect::InputOwnershipKind;
using superconnect::InputOwnershipState;

void require(bool condition, std::string_view message) {
    if (!condition) {
        std::cerr << "FAIL: " << message << '\n';
        std::exit(1);
    }
}

struct Harness {
    std::size_t installs = 0;
    std::size_t releases = 0;
    std::size_t resets = 0;
    std::size_t fatals = 0;
    bool installSucceeds = true;
    bool settleInstall = true;
    bool settleRelease = true;
    bool transportAvailable = true;
    std::uint64_t driverId = 0;
    std::uint64_t resetId = 0;
    std::uint64_t generation = 0;
    std::vector<InputOwnershipState> states;
    InputOwnershipDriver* driver = nullptr;

    InputOwnershipDriverCallbacks callbacks() {
        return {
            .installDriver = [this](std::uint64_t valueGeneration, std::uint64_t valueDriverId) {
                ++installs;
                generation = valueGeneration;
                driverId = valueDriverId;
                if (!settleInstall) return;
                if (installSucceeds) driver->driver_ready(valueGeneration, valueDriverId);
                else driver->driver_failed(valueGeneration, valueDriverId);
            },
            .sendRemoteReset = [this](
                std::uint64_t valueGeneration,
                std::uint64_t valueResetId,
                std::string_view
            ) {
                ++resets;
                resetId = valueResetId;
                driver->reset_send_settled(
                    valueGeneration,
                    valueResetId,
                    transportAvailable
                );
            },
            .releaseDriver = [this](
                std::uint64_t valueGeneration,
                std::uint64_t valueDriverId
            ) {
                ++releases;
                if (settleRelease) driver->driver_released(valueGeneration, valueDriverId);
            },
            .ownershipChanged = [this](std::uint64_t, InputOwnershipState state) {
                states.push_back(state);
            },
            .fatal = [this](std::uint64_t, std::uint32_t) { ++fatals; },
        };
    }
};

void activate(Harness& harness, InputOwnershipDriver& driver, std::uint64_t generation) {
    harness.driver = &driver;
    driver.begin(generation);
    require(driver.state() == InputOwnershipState::remote, "successful hook install enters remote");
    require(driver.generation() == generation, "active generation is retained");
}

void right_alt_is_local_only_and_releases_once() {
    Harness harness;
    InputOwnershipDriver driver(harness.callbacks());
    activate(harness, driver, 7);
    require(driver.route_input(InputOwnershipKind::key), "ordinary key is admitted by Rust");

    driver.escape("right_alt");
    driver.escape("right_alt_repeat");

    require(driver.state() == InputOwnershipState::local, "Right Alt returns ownership local");
    require(harness.resets == 1, "Right Alt emits one remote reset");
    require(harness.releases == 1, "Right Alt emits one driver release");
    require(!driver.route_input(InputOwnershipKind::key), "escape itself cannot be forwarded");
}

void focus_loss_and_disconnect_are_bounded() {
    {
        Harness harness;
        InputOwnershipDriver driver(harness.callbacks());
        activate(harness, driver, 11);
        driver.release_requested("focus_lost");
        require(driver.state() == InputOwnershipState::local, "focus loss returns local");
        require(harness.resets == 1 && harness.releases == 1,
                "focus loss executes reset and release once");
    }
    {
        Harness harness;
        harness.transportAvailable = false;
        InputOwnershipDriver driver(harness.callbacks());
        activate(harness, driver, 12);
        driver.connection_lost(12, "disconnect");
        require(driver.state() == InputOwnershipState::local,
                "unavailable reset transport still returns local");
        require(harness.resets == 1 && harness.releases == 1,
                "disconnect executes reset and release once");
    }
}

void hook_failure_fails_closed_without_remote_reset() {
    Harness harness;
    harness.installSucceeds = false;
    InputOwnershipDriver driver(harness.callbacks());
    harness.driver = &driver;
    driver.begin(21);

    require(driver.state() == InputOwnershipState::local, "hook failure returns local");
    require(harness.installs == 1 && harness.releases == 1,
            "failed partial driver is released once");
    require(harness.resets == 0, "never-remote hook failure does not reset peer input");
    require(harness.fatals == 1, "hook failure is surfaced exactly once");
}

void escape_while_hook_is_arming_cancels_capture() {
    Harness harness;
    harness.settleInstall = false;
    InputOwnershipDriver driver(harness.callbacks());
    harness.driver = &driver;
    driver.begin(22);
    require(driver.state() == InputOwnershipState::arming, "hook install is pending");

    driver.escape("right_alt");
    require(driver.state() == InputOwnershipState::local,
            "Right Alt during arming cancels capture through Rust");
    require(harness.releases == 1 && harness.resets == 0,
            "arming escape releases the driver once without a remote reset");
    driver.driver_ready(22, harness.driverId);
    require(driver.state() == InputOwnershipState::local,
            "late hook-ready callback cannot recapture after escape");
}

void stale_generation_and_late_completions_are_ignored() {
    Harness harness;
    harness.settleInstall = false;
    InputOwnershipDriver driver(harness.callbacks());
    harness.driver = &driver;
    driver.begin(30);
    require(driver.state() == InputOwnershipState::arming, "deferred hook remains arming");

    driver.driver_ready(29, harness.driverId);
    driver.driver_ready(30, harness.driverId + 1);
    require(driver.state() == InputOwnershipState::arming,
            "stale generation and wrong operation cannot arm input");
    driver.driver_ready(30, harness.driverId);
    require(driver.state() == InputOwnershipState::remote, "matching callback enters remote");

    driver.connection_lost(29, "stale_disconnect");
    require(driver.state() == InputOwnershipState::remote,
            "old connection loss cannot release a new owner");

    harness.settleRelease = false;
    driver.release_requested("focus_lost");
    require(driver.state() == InputOwnershipState::releasing, "release waits for driver completion");
    driver.driver_released(29, harness.driverId);
    driver.driver_released(30, harness.driverId + 1);
    require(driver.state() == InputOwnershipState::releasing,
            "late or mismatched release completion is ignored");
    driver.driver_released(30, harness.driverId);
    require(driver.state() == InputOwnershipState::local, "matching release completion returns local");
    driver.driver_released(30, harness.driverId);
    require(harness.releases == 1, "duplicate completion cannot duplicate release effect");
}

void unavailable_runtime_never_installs_or_captures() {
    Harness harness;
    InputOwnershipDriver driver(harness.callbacks(), 0);
    harness.driver = &driver;
    require(!driver.available(), "invalid Rust handle is unavailable");
    driver.begin(40);
    require(driver.state() == InputOwnershipState::local && harness.installs == 0,
            "unavailable core fails closed before hook installation");
    require(!driver.route_input(InputOwnershipKind::pointer),
            "unavailable core cannot admit remote input");
}

}  // namespace

int main() {
    require(sc_windows_input_ownership_active_marker_v1() == 1,
            "Windows links the active typed Rust input ownership adapter");
    right_alt_is_local_only_and_releases_once();
    focus_loss_and_disconnect_are_bounded();
    hook_failure_fails_closed_without_remote_reset();
    escape_while_hook_is_arming_cancels_capture();
    stale_generation_and_late_completions_are_ignored();
    unavailable_runtime_never_installs_or_captures();
    std::cout << "Windows active Rust input ownership tests passed\n";
    return 0;
}
