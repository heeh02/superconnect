#include "win/windows_phone_control.hpp"
#include "superconnect_core.h"
#include "win/windows_input_presentation.hpp"
#include <cmath>
#include <cstdlib>
#include <iostream>
#include <vector>

using namespace superconnect;
void require(bool value, const char* message) {
    if (!value) { std::cerr << "FAIL: " << message << '\n'; std::exit(1); }
}

ReceiverCapabilityBinding exact_binding() {
    ReceiverCapabilityBinding binding;
    binding.negotiated = binding.intentV2 = true;
    binding.projection = CapabilityProjection::mirror;
    binding.peerProfile = {SC_COLLABORATION_INTENT_BIT_ROLE_SOURCE, SC_COLLABORATION_INTENT_BIT_SOURCE_MIRROR,
        SC_COLLABORATION_INTENT_BIT_SINK_WINDOWED, SC_COLLABORATION_INTENT_BIT_INPUT_REMOTE_CONTROL,
        SC_COLLABORATION_INTENT_BIT_TRANSPORT_RELIABLE, SC_COLLABORATION_INTENT_BIT_TOPOLOGY_DIRECT};
    return binding;
}

int main() {
    require(!windows_phone_control_binding({}), "default remote-control binding is not authority");
    auto binding = exact_binding();
    require(windows_phone_control_binding(binding), "exact consented source profile matches resolved binding");
    binding.peerProfile.input_policy_bits |= SC_COLLABORATION_INTENT_BIT_INPUT_VIEW_ONLY;
    require(!windows_phone_control_binding(binding), "broad support mask is not source consent");
    binding = exact_binding();
    HWND window = CreateWindowExW(0, L"STATIC", L"Phone control native fixture", WS_POPUP,
        0, 0, 800, 600, nullptr, nullptr, GetModuleHandleW(nullptr), nullptr);
    require(window != nullptr, "native message target exists");
    std::vector<ScInputEventV1> sent;
    RustReceiverPresentation presentation(true);
    for (const auto event : {
        ReceiverPresentationEvent{ReceiverPresentationFact::listenerListening},
        ReceiverPresentationEvent{ReceiverPresentationFact::admissionAccepted, 7},
        ReceiverPresentationEvent{ReceiverPresentationFact::mediaConfigured, 7, 720, 1280},
        ReceiverPresentationEvent{.fact = ReceiverPresentationFact::mediaProgress, .generation = 7,
            .first = static_cast<std::uint32_t>(ReceiverPresentationProgressPhase::active), .revision = 1},
        ReceiverPresentationEvent{ReceiverPresentationFact::inputLocal, 7}}) {
        require(presentation.apply(event).accepted, "production presentation session initialized");
    }
    std::vector<std::uint64_t> releasedLeases;
    int remoteReports = 0;
    int resets = 0;
    std::function<void(bool)> writerCompletion;
    WindowsInputOwnershipHost host(window, {}, {},
        [&](std::uint64_t sessionGeneration, InputOwnershipState state) {
            require(sessionGeneration == 7, "ownership callback projects connection owner, not capture lease");
            require(presentation.apply({windows_input_presentation_fact(state), sessionGeneration}).accepted,
                "production callback accepted by current Rust presentation session");
            if (state == InputOwnershipState::remote) ++remoteReports;
        }, {},
        [&](std::uint64_t generation, const InputEvent& event) {
            require(generation == 7, "outbound event retains current session owner");
            const auto bytes = encode_input(event);
            require(bytes && bytes->size() == 44, "native consumer emits canonical 44-byte INPUT");
            ScInputEventV1 decoded{};
            decoded.struct_size = sizeof(decoded);
            decoded.api_version = SC_API_VERSION_V1;
            require(sc_input_decode_v1(bytes->data(), bytes->size(), &decoded) == SC_OK,
                "canonical codec accepts actual native event");
            sent.push_back(decoded);
            return true;
        }, [&](std::uint64_t generation, std::uint64_t resetId, std::string, std::function<void(bool)> completion) {
            require(generation == 7 && resetId != 0, "reset operation and owner retained");
            ++resets;
            writerCompletion = std::move(completion);
        });
    WindowsPhoneControl control;
    control.install_menu(window);
    WindowsPhoneControlFacts facts{{7, true, true, binding}, 11, 720, 1280, true, true, true};
    const auto message = [&](UINT type, WPARAM key, LPARAM point) {
        return control.handle_message(window, type, key, point, facts, &host);
    };
    const auto drainRelease = [&] {
        MSG message{};
        while (PeekMessageW(&message, window, WindowsInputOwnershipHost::releaseMessage,
                            WindowsInputOwnershipHost::releaseMessage, PM_REMOVE)) {
            releasedLeases.push_back(message.wParam);
            host.complete_driver_release(message.wParam, message.lParam);
        }
    };
    message(WM_LBUTTONDOWN, 0, MAKELPARAM(400, 300));
    require(sent.empty(), "default opt-out emits no INPUT");
    facts.inputSupported = false;
    message(WM_KEYDOWN, VK_F8, 0);
    require(!control.opted_in(), "view-only receiver cannot opt in even when the peer offers input");
    facts.inputSupported = true;
    facts.peer.recordActive = false;
    message(WM_KEYDOWN, VK_F8, 0);
    require(!control.opted_in(), "Ready without Record cannot opt in");
    facts.peer.recordActive = true;
    message(WM_KEYDOWN, VK_F8, 0);
    require(control.opted_in(), "explicit F8 reaches consented native control");
    message(WM_LBUTTONDOWN, 0, MAKELPARAM(1, 300));
    require(sent.empty(), "letterbox cannot start gesture");
    message(WM_LBUTTONDOWN, 0, MAKELPARAM(400, 300));
    message(WM_MOUSEMOVE, MK_LBUTTON, MAKELPARAM(799, 0));
    message(WM_LBUTTONUP, 0, MAKELPARAM(799, 0));
    require(sent.size() == 3 && sent[0].type == 0 && sent[1].type == 1 && sent[2].type == 2,
        "native down/drag/up order reaches codec");
    require(sent[0].tool == 3 && sent[0].pointer_id == 1 && std::abs(sent[0].x - .5F) < .01F
        && std::abs(sent[0].y - .5F) < .01F && sent[1].x == 1 && sent[1].y == 0
        && sent[2].x == 1 && sent[2].y == 0, "mouse/1 normalized Y-down with out-of-bounds release clamp");
    POINT point{400, 300}; ClientToScreen(window, &point);
    message(WM_MOUSEWHEEL, MAKEWPARAM(0, WHEEL_DELTA), MAKELPARAM(point.x, point.y));
    require(sent.size() == 4 && sent.back().type == 6 && sent.back().scroll_y == 120
        && sent.back().scroll_x == 0
        && std::abs(sent.back().x - .5F) < .01F && std::abs(sent.back().y - .5F) < .01F,
        "one wheel detent sends 120 pixel displacement with unchanged normalized anchor");
    facts.focused = false;
    message(WM_KILLFOCUS, 0, 0); drainRelease();
    require(host.phone_reset_pending() && GetCapture() != window && !control.opted_in(),
        "enqueue is not reset settlement; local capture releases immediately");
    writerCompletion(true);
    host.settle_phone_reset(); drainRelease();
    require(!control.opted_in() && resets == 1 && host.state() == InputOwnershipState::local,
        "focus loss resets and releases real Rust ownership");
    facts.focused = true;
    message(WM_KEYDOWN, VK_F8, 0);
    message(WM_LBUTTONDOWN, 0, MAKELPARAM(400, 300));
    ++facts.geometryRevision;
    message(WM_MOUSEMOVE, 0, MAKELPARAM(400, 300)); drainRelease();
    require(host.phone_reset_pending(), "geometry release waits for writer outcome");
    writerCompletion(false);
    host.settle_phone_reset(); drainRelease();
    require(!control.opted_in() && resets == 2, "replacement geometry releases held gesture");
    facts.peer.binding->inputPolicy = capability_intent_v2_wire::CapabilityIntentV2InputPolicy::view_only;
    message(WM_KEYDOWN, VK_F8, 0);
    require(!control.opted_in(), "resolved VIEW_ONLY cannot reuse prior control authorization");
    host.shutdown();
    DestroyWindow(window);
    require(remoteReports == 2 && releasedLeases.size() == 2
        && releasedLeases[0] == 1 && releasedLeases[1] == 2,
        "both distinct ownership leases project to the same connection session");
    std::cout << "PASS: ownership leases 1/2 both accepted by presentation session 7\n";
    ReceiverCapabilityBinding legacy;
    legacy.negotiated = true;
    legacy.projection = CapabilityProjection::mirror;
    require(!windows_legacy_input_binding(legacy), "negotiated v1 mirror must not bypass phone opt-in");
    legacy.projection = CapabilityProjection::extend;
    require(windows_legacy_input_binding(legacy), "non-mirror legacy relative input remains available");
    std::cout << "PASS: native opt-in, exact binding, normalized INPUT, scroll and release\n";
}
