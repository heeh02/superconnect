#include "win/windows_receiver_view.hpp"
#include "win/windows_window_controller.hpp"
#include "win/windows_video_pipeline.hpp"
#include "presentation/receiver_content_geometry.hpp"
#include "core/rust_receiver_presentation.hpp"
#include "win/windows_input_presentation.hpp"
#include <iostream>
#include <cstdlib>
#include <utility>

void require(bool condition, const char* message) {
    if (!condition) { std::cerr << "FAIL: " << message << '\n'; std::exit(1); }
}

int main() {
    using namespace superconnect;
    HWND window = CreateWindowExW(0, L"STATIC", L"Mirror geometry fixture", WS_POPUP,
        0, 0, 800, 600, nullptr, nullptr, GetModuleHandleW(nullptr), nullptr);
    if (!window) return 2;
    RustReceiverPresentation presentation(true);
    const auto apply = [&](ReceiverPresentationEvent event) {
        require(presentation.apply(event).accepted, "production presentation event accepted");
        if (windows_should_reproject_native_input(event.fact)) {
            require(presentation.apply({ReceiverPresentationFact::inputLocal, event.generation}).accepted,
                "native local ownership reprojected after progress");
        }
    };
    apply({ReceiverPresentationFact::listenerListening});
    apply({ReceiverPresentationFact::admissionAccepted, 1});
    std::uint64_t revision = 0;
    const auto configure = [&](int width, int height) {
        apply({ReceiverPresentationFact::mediaConfigured, 1,
            static_cast<std::uint32_t>(width), static_cast<std::uint32_t>(height)});
        for (const auto phase : {ReceiverPresentationProgressPhase::awaitingAnchor,
                                 ReceiverPresentationProgressPhase::active}) {
            apply({.fact = ReceiverPresentationFact::mediaProgress, .generation = 1,
                .first = static_cast<std::uint32_t>(phase),
                .second = static_cast<std::uint32_t>(phase == ReceiverPresentationProgressPhase::active
                    ? ReceiverPresentationBottleneck::none : ReceiverPresentationBottleneck::awaitingAnchor),
                .revision = ++revision});
        }
        return presentation.snapshot();
    };
    auto snapshot = configure(720, 1280);
    require(snapshot.phase == ReceiverPhase::streaming && snapshot.anchorDecoded
        && !snapshot.anchorPresented, "real progress reaches Streaming without anchorPresented producer");
    WindowsReceiverView view;
    const bool outside = view.hit_begin_input(window, 1, 300, snapshot);
    const bool inside = view.hit_begin_input(window, 400, 300, snapshot);
    require(inside, "production Streaming snapshot retains legacy content entry without synthetic anchorPresented");
    if (outside || !inside) {
        std::cerr << "FAIL: presented portrait content excludes letterbox from native input hit test\n";
        return 1;
    }
    require(!view.diagnostics_visible(), "diagnostics are opt-in");
    const auto normal = receiver_window_layout(800, 600, 96);
    require(normal.inspector.width == 0 && normal.inspector.height == 0,
        "default layout reserves no diagnostic placeholder");
    view.toggle_diagnostics();
    require(view.diagnostics_visible() && receiver_window_layout(800, 600, 96, true).inspector.width > 0,
        "optional diagnostics remain reachable");
    WindowsWindowController controller;
    for (const auto dimensions : {std::pair{720, 1280}, std::pair{1280, 720}}) {
        controller.media_configured(window, dimensions.first, dimensions.second);
        RECT client{}, outer{};
        GetClientRect(window, &client);
        GetWindowRect(window, &outer);
        MONITORINFO monitor{sizeof(MONITORINFO)};
        require(GetMonitorInfoW(MonitorFromWindow(window, MONITOR_DEFAULTTONEAREST), &monitor),
            "fixture has a real monitor work area");
        require(outer.left >= monitor.rcWork.left && outer.top >= monitor.rcWork.top
            && outer.right <= monitor.rcWork.right && outer.bottom <= monitor.rcWork.bottom,
            "configured mirror stays within actual work area");
        const auto content = receiver_content_rect(dimensions.first, dimensions.second, client.right, client.bottom);
        require(content.x <= 1 && content.y <= 1 && content.width >= client.right - 2
            && content.height >= client.bottom - 2, "native window follows portrait and orientation aspect");
        snapshot = configure(dimensions.first, dimensions.second);
        require(view.hit_begin_input(window, content.x + content.width / 2,
            content.y + content.height / 2, snapshot), "render rectangle center remains input content");
        MINMAXINFO minimum{};
        controller.apply_minimum(window, &minimum);
        require(minimum.ptMinTrackSize.x <= client.right && minimum.ptMinTrackSize.y <= client.bottom,
            "phone can shrink below initial geometry");
    }
    require(!receiver_content_rect(0, 1280, 800, 600).contains(0, 0), "missing geometry fails closed");
    {
        WindowsVideoPipeline pipeline(window, [](std::uint64_t) {}, {}, {}, {}, {}, {});
        pipeline.configure(1, VideoConfig{720, 1280, 30});
        require(!pipeline.input_geometry_current(1, 720, 1280),
            "accepted portrait config is not a presented frame");
        pipeline.configure(1, VideoConfig{1280, 720, 30});
        require(!pipeline.input_geometry_current(1, 720, 1280)
            && !pipeline.input_geometry_current(1, 1280, 720),
            "orientation replacement cannot reuse prior input geometry");
        pipeline.resize();
        require(!pipeline.input_geometry_current(1, 1280, 720),
            "resize awaits actual current-size Present before input");
        pipeline.stop();
    }
    DestroyWindow(window);
    std::cout << "PASS: native portrait/orientation/work-area, optional diagnostics and content hit test\n";
    return 0;
}
