#include "superconnect_linux_media_v1.h"

#include <X11/Xlib.h>
#include <X11/Xutil.h>

#include <atomic>
#include <chrono>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <thread>
#include <time.h>
#include <unistd.h>

namespace {
std::atomic<unsigned int> unrelated_x_error_count{0};

int count_unrelated_x_error(Display *, XErrorEvent *) {
    unrelated_x_error_count.fetch_add(1, std::memory_order_relaxed);
    return 0;
}

struct SmokeState {
    Display *source_display = nullptr;
    Window source_window = None;
    GC source_gc = nullptr;
    unsigned long colors[5] = {};
    int color_count = 0;
    ScLinuxX11V1 *x11 = nullptr;
    uint64_t receiver_window = 0;
    uint64_t tiny_receiver_window = 0;
    ScLinuxH264EncoderV1 *encoder = nullptr;
    ScLinuxH264DecoderV1 *decoder = nullptr;

    ~SmokeState() {
        if (decoder) sc_linux_h264_decoder_destroy_v1(decoder);
        if (encoder) sc_linux_h264_encoder_destroy_v1(encoder);
        if (x11 && tiny_receiver_window) sc_linux_x11_window_destroy_v1(x11, tiny_receiver_window);
        if (x11 && receiver_window) sc_linux_x11_window_destroy_v1(x11, receiver_window);
        if (x11) sc_linux_x11_close_v1(x11);
        if (source_display) {
            if (source_gc) XFreeGC(source_display, source_gc);
            if (source_window) XDestroyWindow(source_display, source_window);
            if (color_count) XFreeColors(source_display, DefaultColormap(source_display,
                DefaultScreen(source_display)), colors, color_count, 0);
            XFlush(source_display);
            XCloseDisplay(source_display);
        }
    }
};

bool check(int32_t status, const char *operation) {
    if (status == SC_LINUX_MEDIA_OK_V1) return true;
    std::fprintf(stderr, "%s failed (status=%d): %s\n", operation, status,
                 sc_linux_media_last_error_v1());
    return false;
}

unsigned long allocate_color(Display *display, uint16_t red, uint16_t green, uint16_t blue) {
    XColor color = {};
    color.red = red;
    color.green = green;
    color.blue = blue;
    color.flags = DoRed | DoGreen | DoBlue;
    if (!XAllocColor(display, DefaultColormap(display, DefaultScreen(display)), &color)) return 0;
    return color.pixel;
}

void paint_source(SmokeState &state, int frame_number) {
    const int width = 320;
    const int height = 180;
    XSetForeground(state.source_display, state.source_gc, state.colors[frame_number % state.color_count]);
    XFillRectangle(state.source_display, state.source_window, state.source_gc, 0, 0, width, height);
    XSetForeground(state.source_display, state.source_gc, state.colors[(frame_number + 1) % state.color_count]);
    XFillRectangle(state.source_display, state.source_window, state.source_gc,
                   (frame_number * 37) % 240, 0, 80, height / 2);
    XSetForeground(state.source_display, state.source_gc, state.colors[(frame_number + 2) % state.color_count]);
    XFillRectangle(state.source_display, state.source_window, state.source_gc,
                   0, height / 2, 160, height / 2);
    XFlush(state.source_display);
    XSync(state.source_display, False);
}

uint64_t monotonic_ns() {
    struct timespec value = {};
    if (clock_gettime(CLOCK_MONOTONIC, &value) != 0) return 0;
    return static_cast<uint64_t>(value.tv_sec) * 1000000000ull +
           static_cast<uint64_t>(value.tv_nsec);
}

bool frame_has_color(const ScLinuxBgraFrameV1 &frame) {
    for (uint32_t y = 0; y < frame.height; ++y) {
        for (uint32_t x = 0; x < frame.width; ++x) {
            const uint8_t *pixel = frame.data + static_cast<size_t>(y) * frame.stride + x * 4u;
            if (pixel[0] || pixel[1] || pixel[2]) return true;
        }
    }
    return false;
}

uint64_t hash_frame(const ScLinuxBgraFrameV1 &frame) {
    uint64_t hash = 1469598103934665603ull;
    const uint64_t bytes = static_cast<uint64_t>(frame.stride) * frame.height;
    for (uint64_t i = 0; i < bytes; ++i) {
        hash ^= frame.data[i];
        hash *= 1099511628211ull;
    }
    return hash;
}

bool has_nal(const ScLinuxH264PacketV1 &packet, uint8_t wanted) {
    for (uint64_t i = 0; i + 3 < packet.size; ++i) {
        uint64_t header = 0;
        if (packet.data[i] == 0 && packet.data[i + 1] == 0 && packet.data[i + 2] == 1) {
            header = i + 3;
        } else if (i + 4 < packet.size && packet.data[i] == 0 && packet.data[i + 1] == 0 &&
                   packet.data[i + 2] == 0 && packet.data[i + 3] == 1) {
            header = i + 4;
        }
        if (header && header < packet.size && (packet.data[header] & 0x1fu) == wanted) return true;
    }
    return false;
}

bool set_status(SmokeState &state, const char *status) {
    return check(sc_linux_x11_window_set_status_v1(state.x11, state.receiver_window,
        reinterpret_cast<const uint8_t *>(status), std::strlen(status)), "set status");
}

bool drain_events(SmokeState &state, bool expect_resize) {
    ScLinuxX11EventV1 event = {};
    int32_t result;
    while ((result = sc_linux_x11_poll_event_v1(state.x11, &event)) == SC_LINUX_MEDIA_OK_V1) {
        if (event.kind == SC_LINUX_X11_RESIZE_V1 && event.window_id == state.receiver_window &&
            event.width == 288 && event.height == 194) {
            expect_resize = false;
        }
    }
    return result == SC_LINUX_MEDIA_AGAIN_V1 && !expect_resize;
}

bool check_repaint(SmokeState &state, uint64_t last_hash) {
    auto capture = [&](ScLinuxBgraFrameV1 &frame) {
        return check(sc_linux_x11_capture_bgra_v1(state.x11, state.receiver_window, &frame),
                     "capture repainted drawable");
    };
    if (!drain_events(state, false)) return false;
    XClearArea(state.source_display, state.receiver_window, 0, 0, 0, 0, True);
    XSync(state.source_display, False);
    ScLinuxBgraFrameV1 image = {};
    if (!capture(image)) return false;
    const bool cleared = !frame_has_color(image);
    sc_linux_bgra_frame_free_v1(&image);
    if (!cleared || !drain_events(state, false) || !capture(image)) return false;
    const bool restored = hash_frame(image) == last_hash;
    uint8_t center[4];
    std::memcpy(center, image.data + (image.height / 2 + 16) * image.stride + image.width / 2 * 4, 4);
    sc_linux_bgra_frame_free_v1(&image);
    if (!restored) return false;

    XResizeWindow(state.source_display, state.receiver_window, 288, 194);
    XSync(state.source_display, False);
    if (!drain_events(state, true) || !capture(image)) return false;
    const bool retained = image.width == 288 && image.height == 194 &&
                          std::memcmp(image.data + 113 * image.stride + 144 * 4, center, 4) == 0;
    sc_linux_bgra_frame_free_v1(&image);
    if (!retained) return false;

    // A square replaces a landscape frame. Previous image pixels must not leak into the bars.
    uint8_t square[16 * 16 * 4];
    std::memset(square, 255, sizeof(square));
    ScLinuxBgraFrameV1 white = {square, sizeof(square), 16, 16, 64, 0};
    // Present at the latest size before older configure events have been processed.
    XResizeWindow(state.source_display, state.receiver_window, 24, 16);
    XResizeWindow(state.source_display, state.receiver_window, 288, 194);
    XSync(state.source_display, False);
    if (!check(sc_linux_x11_present_bgra_v1(state.x11, state.receiver_window, &white),
               "submit square after resize") || !drain_events(state, true) || !capture(image)) return false;
    bool fitted = image.width == 288 && image.height == 194;
    for (uint32_t y = 32; y < image.height && fitted; ++y) {
        for (uint32_t x = 0; x < image.width; ++x) {
            const auto *pixel = image.data + y * image.stride + x * 4;
            const bool inside = x >= 63 && x < 225;
            if (inside ? pixel[0] < 240 : (pixel[0] || pixel[1] || pixel[2])) fitted = false;
        }
    }
    sc_linux_bgra_frame_free_v1(&image);
    return fitted;
}
}

int main() {
    SmokeState state;
    state.source_display = XOpenDisplay(nullptr);
    if (!state.source_display) {
        std::fprintf(stderr, "source XOpenDisplay failed\n");
        return 2;
    }
    const int screen = DefaultScreen(state.source_display);
    state.source_window = XCreateSimpleWindow(state.source_display, RootWindow(state.source_display, screen),
                                               0, 0, 320, 180, 0,
                                               BlackPixel(state.source_display, screen),
                                               BlackPixel(state.source_display, screen));
    if (!state.source_window) {
        std::fprintf(stderr, "controlled source XCreateSimpleWindow failed\n");
        return 2;
    }
    XStoreName(state.source_display, state.source_window, "Superconnect controlled capture source");
    state.source_gc = XCreateGC(state.source_display, state.source_window, 0, nullptr);
    if (!state.source_gc) {
        std::fprintf(stderr, "controlled source XCreateGC failed\n");
        return 2;
    }
    const uint16_t rgb[5][3] = {{50000, 5000, 5000}, {5000, 50000, 5000}, {5000, 5000, 50000},
                                {50000, 35000, 3000}, {30000, 5000, 45000}};
    for (int i = 0; i < 5; ++i) {
        state.colors[i] = allocate_color(state.source_display, rgb[i][0], rgb[i][1], rgb[i][2]);
        if (!state.colors[i]) {
            std::fprintf(stderr, "controlled source color allocation failed\n");
            return 2;
        }
        ++state.color_count;
    }
    XMapRaised(state.source_display, state.source_window);
    XSync(state.source_display, False);
    XWindowAttributes source_attributes = {};
    bool source_viewable = false;
    for (int attempt = 0; attempt < 50; ++attempt) {
        if (XGetWindowAttributes(state.source_display, state.source_window, &source_attributes) &&
            source_attributes.map_state == IsViewable) {
            source_viewable = true;
            break;
        }
        std::this_thread::sleep_for(std::chrono::milliseconds(20));
        XSync(state.source_display, False);
    }
    if (!source_viewable) {
        std::fprintf(stderr, "controlled source window did not become viewable (map_state=%d)\n",
                     source_attributes.map_state);
        return 2;
    }
    if (!check(sc_linux_x11_open_v1(&state.x11), "open X11 context")) return 2;
    const char *title = "Superconnect native media smoke receiver";
    if (!check(sc_linux_x11_window_create_v1(state.x11,
            reinterpret_cast<const uint8_t *>(title), std::strlen(title), 480, 320,
            &state.receiver_window), "create receiver window")) return 2;
    if (!set_status(state, "SMOKE: X11 CAPTURE > H264 > BGRA | Y ACCEPT N REJECT S/ESC STOP")) return 2;
    if (!check(sc_linux_h264_encoder_create_v1(320, 180, 30, 1, 1500000,
            &state.encoder), "create low-delay H.264 encoder")) return 2;
    if (!check(sc_linux_h264_decoder_create_v1(&state.decoder), "create H.264 decoder")) return 2;
    bool receiver_viewable = false;
    XWindowAttributes receiver_attributes = {};
    for (int attempt = 0; attempt < 50; ++attempt) {
        if (XGetWindowAttributes(state.source_display,
                static_cast<Window>(state.receiver_window), &receiver_attributes) &&
            receiver_attributes.map_state == IsViewable) {
            receiver_viewable = true;
            break;
        }
        std::this_thread::sleep_for(std::chrono::milliseconds(20));
        XSync(state.source_display, False);
    }
    if (!receiver_viewable) {
        std::fprintf(stderr, "receiver window did not become viewable (map_state=%d)\n",
                     receiver_attributes.map_state);
        return 2;
    }
    const char *tiny_title = "Superconnect tiny-height render check";
    if (!check(sc_linux_x11_window_create_v1(state.x11,
            reinterpret_cast<const uint8_t *>(tiny_title), std::strlen(tiny_title), 24, 16,
            &state.tiny_receiver_window), "create tiny-height receiver")) return 2;
    bool tiny_viewable = false;
    XWindowAttributes tiny_attributes = {};
    for (int attempt = 0; attempt < 50; ++attempt) {
        if (XGetWindowAttributes(state.source_display,
                static_cast<Window>(state.tiny_receiver_window), &tiny_attributes) &&
            tiny_attributes.map_state == IsViewable && tiny_attributes.height <= 32) {
            tiny_viewable = true;
            break;
        }
        std::this_thread::sleep_for(std::chrono::milliseconds(20));
        XSync(state.source_display, False);
    }
    if (!tiny_viewable) {
        std::fprintf(stderr, "tiny receiver did not map at height <= 32 (height=%d map_state=%d)\n",
                     tiny_attributes.height, tiny_attributes.map_state);
        return 2;
    }
    // Xvfb has no window manager to separate our drawables. Obscured pixels are undefined.
    XMoveWindow(state.source_display, state.receiver_window, 320, 0);
    XMoveWindow(state.source_display, state.tiny_receiver_window, 0, 180);
    XSync(state.source_display, False);
    std::printf("SMOKE_STARTED pid=%ld source_xid=%lu receiver_xid=%llu tiny_receiver_xid=%llu tiny_height=%d\n",
                static_cast<long>(getpid()), static_cast<unsigned long>(state.source_window),
                static_cast<unsigned long long>(state.receiver_window),
                static_cast<unsigned long long>(state.tiny_receiver_window), tiny_attributes.height);
    std::fflush(stdout);
    uint64_t previous_capture_hash = 0;
    uint64_t previous_decoded_hash = 0;
    uint64_t previous_render_hash = 0;
    uint64_t previous_tiny_hash = 0;
    unsigned int presentations = 0;
    unsigned int tiny_presentations = 0;
    for (int frame_number = 0; frame_number < 6; ++frame_number) {
        paint_source(state, frame_number);
        ScLinuxBgraFrameV1 captured = {};
        const uint64_t capture_start_ns = monotonic_ns();
        const int32_t capture_status = sc_linux_x11_capture_bgra_v1(state.x11,
            static_cast<uint64_t>(state.source_window), &captured);
        const uint64_t capture_effect_ns = monotonic_ns() - capture_start_ns;
        if (!check(capture_status, "capture explicit source XID")) return 3;
        const uint64_t capture_hash = hash_frame(captured);
        const uint64_t capture_ns = captured.captured_monotonic_ns;
        if (frame_number > 0 && capture_hash == previous_capture_hash) {
            sc_linux_bgra_frame_free_v1(&captured);
            std::fprintf(stderr, "capture did not observe changing source drawable pixels\n");
            return 3;
        }
        previous_capture_hash = capture_hash;
        ScLinuxH264PacketV1 packet = {};
        const uint64_t encode_start_ns = monotonic_ns();
        const int32_t encoded = sc_linux_h264_encode_bgra_v1(state.encoder, &captured,
            frame_number, frame_number == 0 || frame_number == 3, &packet);
        const uint64_t encode_effect_ns = monotonic_ns() - encode_start_ns;
        sc_linux_bgra_frame_free_v1(&captured);
        if (!check(encoded, "encode captured BGRA")) return 3;
        const uint64_t encoded_bytes = packet.size;
        if (packet.size == 0 || packet.pts != frame_number) {
            sc_linux_h264_packet_free_v1(&packet);
            std::fprintf(stderr, "encoder returned no packet or unexpected PTS\n");
            return 3;
        }
        if ((frame_number == 0 || frame_number == 3) &&
            (!(packet.flags & SC_LINUX_H264_KEY_FRAME_V1) || !has_nal(packet, 5) ||
             !has_nal(packet, 7) || !has_nal(packet, 8))) {
            sc_linux_h264_packet_free_v1(&packet);
            std::fprintf(stderr, "forced IDR did not carry expected Annex-B SPS/PPS\n");
            return 3;
        }
        ScLinuxBgraFrameV1 decoded = {};
        int64_t decoded_pts = -1;
        uint32_t key_frame = 0;
        const uint64_t decode_start_ns = monotonic_ns();
        const int32_t decode_status = sc_linux_h264_decode_v1(state.decoder,
            packet.data, packet.size, packet.pts, &decoded, &decoded_pts, &key_frame);
        const uint64_t decode_effect_ns = monotonic_ns() - decode_start_ns;
        sc_linux_h264_packet_free_v1(&packet);
        if (!check(decode_status, "decode Annex-B access unit")) return 3;
        if (decoded_pts != frame_number || decoded.width != 320 || decoded.height != 180) {
            sc_linux_bgra_frame_free_v1(&decoded);
            std::fprintf(stderr, "decoded frame PTS or dimensions do not match source\n");
            return 3;
        }
        const uint64_t decoded_hash = hash_frame(decoded);
        const uint64_t decode_ns = decoded.captured_monotonic_ns;
        if (frame_number > 0 && decoded_hash == previous_decoded_hash) {
            sc_linux_bgra_frame_free_v1(&decoded);
            std::fprintf(stderr, "decoder did not produce changing pixels\n");
            return 3;
        }
        previous_decoded_hash = decoded_hash;
        const uint64_t present_start_ns = monotonic_ns();
        const int32_t present_status = sc_linux_x11_present_bgra_v1(
            state.x11, state.receiver_window, &decoded);
        const uint64_t present_submit_ns = monotonic_ns() - present_start_ns;
        if (!check(present_status, "submit decoded frame to receiver XID")) {
            sc_linux_bgra_frame_free_v1(&decoded);
            return 3;
        }
        ++presentations;
        ScLinuxBgraFrameV1 rendered = {};
        const uint64_t readback_start_ns = monotonic_ns();
        const int32_t readback_status = sc_linux_x11_capture_bgra_v1(
            state.x11, state.receiver_window, &rendered);
        const uint64_t readback_effect_ns = monotonic_ns() - readback_start_ns;
        if (!check(readback_status, "read back receiver drawable")) {
            sc_linux_bgra_frame_free_v1(&decoded);
            return 3;
        }
        const uint64_t render_hash = hash_frame(rendered);
        const uint64_t render_ns = rendered.captured_monotonic_ns;
        if (frame_number > 0 && render_hash == previous_render_hash) {
            sc_linux_bgra_frame_free_v1(&rendered);
            sc_linux_bgra_frame_free_v1(&decoded);
            std::fprintf(stderr, "receiver drawable did not change after presentation\n");
            return 3;
        }
        previous_render_hash = render_hash;
        sc_linux_bgra_frame_free_v1(&rendered);
        if (!check(sc_linux_x11_present_bgra_v1(state.x11, state.tiny_receiver_window, &decoded),
                   "submit decoded frame to tiny-height receiver")) {
            sc_linux_bgra_frame_free_v1(&decoded);
            return 3;
        }
        ++tiny_presentations;
        ScLinuxBgraFrameV1 tiny_rendered = {};
        if (!check(sc_linux_x11_capture_bgra_v1(state.x11, state.tiny_receiver_window,
                &tiny_rendered), "read back tiny-height receiver drawable")) {
            sc_linux_bgra_frame_free_v1(&decoded);
            return 3;
        }
        const uint64_t tiny_hash = hash_frame(tiny_rendered);
        const bool tiny_has_color = frame_has_color(tiny_rendered);
        sc_linux_bgra_frame_free_v1(&tiny_rendered);
        if (!tiny_has_color || (frame_number > 0 && tiny_hash == previous_tiny_hash)) {
            sc_linux_bgra_frame_free_v1(&decoded);
            std::fprintf(stderr, "tiny-height receiver did not display changing image pixels\n");
            return 3;
        }
        previous_tiny_hash = tiny_hash;
        if (frame_number == 0 || frame_number == 3) {
            const char *dynamic_title = frame_number == 0
                ? "Superconnect media smoke - IDR frame 1"
                : "Superconnect media smoke - forced IDR frame 4";
            if (!check(sc_linux_x11_window_set_title_v1(state.x11, state.receiver_window,
                    reinterpret_cast<const uint8_t *>(dynamic_title), std::strlen(dynamic_title)),
                    "update receiver title")) {
                sc_linux_bgra_frame_free_v1(&decoded);
                return 3;
            }
            if (!set_status(state, frame_number == 0
                ? "FRAME 1/6 DECODED | Y ACCEPT N REJECT S/ESC STOP"
                : "FORCED IDR FRAME 4/6 | Y ACCEPT N REJECT S/ESC STOP")) {
                sc_linux_bgra_frame_free_v1(&decoded);
                return 3;
            }
        }
        std::printf("frame=%d capture_effect_ns=%llu capture_ns=%llu capture_hash=%016llx encode_effect_ns=%llu encoded_bytes=%llu pts=%lld decode_effect_ns=%llu key=%u decoded_ns=%llu decoded_hash=%016llx present_submit_ns=%llu readback_effect_ns=%llu render_ns=%llu render_hash=%016llx submitted=1\n",
            frame_number,
            static_cast<unsigned long long>(capture_effect_ns),
            static_cast<unsigned long long>(capture_ns),
            static_cast<unsigned long long>(capture_hash),
            static_cast<unsigned long long>(encode_effect_ns),
            static_cast<unsigned long long>(encoded_bytes),
            static_cast<long long>(decoded_pts),
            static_cast<unsigned long long>(decode_effect_ns), key_frame,
            static_cast<unsigned long long>(decode_ns),
            static_cast<unsigned long long>(decoded_hash),
            static_cast<unsigned long long>(present_submit_ns),
            static_cast<unsigned long long>(readback_effect_ns),
            static_cast<unsigned long long>(render_ns),
            static_cast<unsigned long long>(render_hash));
        sc_linux_bgra_frame_free_v1(&decoded);
        std::this_thread::sleep_for(std::chrono::milliseconds(70));
    }
    if (!check_repaint(state, previous_render_hash)) {
        std::fprintf(stderr, "receiver exposure, resize or letterbox check failed\n");
        return 3;
    }
    std::printf("REPAINT_OK expose=1 resize=1 letterbox=1\n");
    const Window stale_source_xid = state.source_window;
    XErrorHandler previous_handler = XSetErrorHandler(count_unrelated_x_error);
    XDestroyWindow(state.source_display, stale_source_xid);
    state.source_window = None;
    XSync(state.source_display, False);
    ScLinuxBgraFrameV1 stale_capture = {};
    const int32_t stale_status = sc_linux_x11_capture_bgra_v1(state.x11,
        static_cast<uint64_t>(stale_source_xid), &stale_capture);
    XWindowAttributes stale_attributes = {};
    XGetWindowAttributes(state.source_display, stale_source_xid, &stale_attributes);
    XSync(state.source_display, False);
    const unsigned int forwarded_errors = unrelated_x_error_count.load(std::memory_order_relaxed);
    XErrorHandler handler_after_capture = XSetErrorHandler(previous_handler);
    if (stale_capture.data) sc_linux_bgra_frame_free_v1(&stale_capture);
    if (stale_status != SC_LINUX_MEDIA_ERROR_V1 || handler_after_capture != count_unrelated_x_error ||
        forwarded_errors != 1u) {
        std::fprintf(stderr, "destroyed XID capture or prior X error handler check failed (status=%d forwarded=%u)\n",
                     stale_status, forwarded_errors);
        return 4;
    }
    std::printf("STALE_XID_REJECTED status=%d prior_handler_restored=1 unrelated_display_error_forwarded=%u\n",
                stale_status, forwarded_errors);
    std::printf("SMOKE_OK captured=6 encoded=6 decoded=6 render_submissions=%u receiver_drawable_readbacks=6 tiny_height_submissions=%u tiny_height_readbacks=6\n",
                presentations, tiny_presentations);
    std::fflush(stdout);
    std::this_thread::sleep_for(std::chrono::milliseconds(1500));
    return 0;
}
