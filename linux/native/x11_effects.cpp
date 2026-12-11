#include "linux_media_internal.hpp"

#include <X11/Xatom.h>
#include <X11/Xlib.h>
#include <X11/Xutil.h>
#include <X11/keysym.h>
#include "x11_error_trap.hpp"
#include "x11_presentation.hpp"

#include <cstring>
#include <map>
#include <mutex>
#include <string>

using sc_linux_media::fail;
using sc_linux_media::guarded;

namespace {
constexpr size_t kMaxTitleBytes = 4096;
constexpr size_t kMaxStatusBytes = 2048;
}

struct ScLinuxX11V1 {
    Display *display = nullptr;
    int screen = 0;
    Atom wm_delete = None;
    Atom net_wm_name = None;
    Atom utf8_string = None;
    XFontStruct *font = nullptr;
    std::map<Window, sc_linux_x11_internal::WindowSurface> windows;
    std::mutex mutex;
};

namespace {
using sc_linux_x11_internal::ScopedXErrorTrap;

int32_t set_window_title(ScLinuxX11V1 *x11, Window window,
                         const uint8_t *bytes, uint64_t length) {
    if ((!bytes && length != 0) || length > kMaxTitleBytes ||
        (bytes && std::memchr(bytes, 0, static_cast<size_t>(length)))) {
        return fail(SC_LINUX_MEDIA_INVALID_V1, "invalid UTF-8 window title");
    }
    const std::string title(reinterpret_cast<const char *>(bytes ? bytes :
                                                         reinterpret_cast<const uint8_t *>("")),
                            static_cast<size_t>(length));
    XStoreName(x11->display, window, title.c_str());
    XChangeProperty(x11->display, window, x11->net_wm_name, x11->utf8_string, 8,
                    PropModeReplace,
                    reinterpret_cast<const unsigned char *>(title.data()),
                    static_cast<int>(title.size()));
    return SC_LINUX_MEDIA_OK_V1;
}

unsigned long component_from_pixel(unsigned long pixel, unsigned long mask) {
    if (!mask) return 0;
    const unsigned int shift = static_cast<unsigned int>(__builtin_ctzl(mask));
    const unsigned long maximum = mask >> shift;
    if (!maximum || (maximum & (maximum + 1ul)) != 0) return 0;
    const unsigned long value = (pixel & mask) >> shift;
    return (value * 255ul + maximum / 2ul) / maximum;
}

bool is_rgb_visual(const Visual *visual) {
    return visual && (visual->c_class == TrueColor || visual->c_class == DirectColor) &&
           visual->red_mask && visual->green_mask && visual->blue_mask;
}
}

extern "C" int32_t sc_linux_x11_open_v1(ScLinuxX11V1 **out_x11) {
    return guarded([&]() -> int32_t {
        if (!out_x11) return fail(SC_LINUX_MEDIA_INVALID_V1, "null X11 output handle");
        *out_x11 = nullptr;
        static std::once_flag init_once;
        static int threads_ready = 0;
        std::call_once(init_once, [] { threads_ready = XInitThreads(); });
        if (!threads_ready) {
            return fail(SC_LINUX_MEDIA_ERROR_V1, "XInitThreads failed");
        }
        Display *display = XOpenDisplay(nullptr);
        if (!display) return fail(SC_LINUX_MEDIA_ERROR_V1, "cannot open the configured X11 display");
        ScLinuxX11V1 *x11 = nullptr;
        try {
            x11 = new ScLinuxX11V1();
        } catch (...) {
            XCloseDisplay(display);
            throw;
        }
        x11->display = display;
        x11->screen = DefaultScreen(display);
        x11->wm_delete = XInternAtom(display, "WM_DELETE_WINDOW", False);
        x11->net_wm_name = XInternAtom(display, "_NET_WM_NAME", False);
        x11->utf8_string = XInternAtom(display, "UTF8_STRING", False);
        x11->font = XLoadQueryFont(display, "fixed");
        *out_x11 = x11;
        return SC_LINUX_MEDIA_OK_V1;
    });
}

extern "C" void sc_linux_x11_close_v1(ScLinuxX11V1 *x11) {
    if (!x11) return;
    {
        std::lock_guard<std::mutex> lock(x11->mutex);
        if (x11->display) {
            for (auto &entry : x11->windows) {
                XDestroyWindow(x11->display, entry.first);
            }
            x11->windows.clear();
            if (x11->font) XFreeFont(x11->display, x11->font);
            XFlush(x11->display);
            XCloseDisplay(x11->display);
            x11->display = nullptr;
        }
    }
    delete x11;
}

extern "C" int32_t sc_linux_x11_window_create_v1(ScLinuxX11V1 *x11,
                                                   const uint8_t *title_utf8,
                                                   uint64_t title_len,
                                                   uint32_t width,
                                                   uint32_t height,
                                                   uint64_t *out_window_id) {
    return guarded([&]() -> int32_t {
        if (!x11 || !out_window_id || !title_utf8 || title_len == 0 ||
            width == 0 || height == 0 || width > sc_linux_media::kMaxDimension ||
            height > sc_linux_media::kMaxDimension || title_len > kMaxTitleBytes ||
            std::memchr(title_utf8, 0, static_cast<size_t>(title_len))) {
            return fail(SC_LINUX_MEDIA_INVALID_V1, "invalid X11 window parameters");
        }
        *out_window_id = 0;
        std::lock_guard<std::mutex> lock(x11->mutex);
        if (!x11->display) return fail(SC_LINUX_MEDIA_ERROR_V1, "X11 display is closed");
        Window window = XCreateSimpleWindow(x11->display, RootWindow(x11->display, x11->screen),
                                            0, 0, width, height, 0,
                                            BlackPixel(x11->display, x11->screen),
                                            BlackPixel(x11->display, x11->screen));
        if (!window) return fail(SC_LINUX_MEDIA_ERROR_V1, "XCreateSimpleWindow failed");
        try {
            auto &surface = x11->windows.try_emplace(window, x11->display, window, x11->font).first->second;
            int32_t status = surface.resize(width, height);
            if (status == SC_LINUX_MEDIA_OK_V1) {
                status = set_window_title(x11, window, title_utf8, title_len);
            }
            if (status != SC_LINUX_MEDIA_OK_V1) {
                x11->windows.erase(window);
                XDestroyWindow(x11->display, window);
                return status;
            }
            XSelectInput(x11->display, window, StructureNotifyMask | KeyPressMask | ExposureMask);
            XSetWMProtocols(x11->display, window, &x11->wm_delete, 1);
            XMapRaised(x11->display, window);
            surface.repaint();
        } catch (...) {
            x11->windows.erase(window);
            XDestroyWindow(x11->display, window);
            throw;
        }
        *out_window_id = static_cast<uint64_t>(window);
        return SC_LINUX_MEDIA_OK_V1;
    });
}

extern "C" int32_t sc_linux_x11_window_set_title_v1(ScLinuxX11V1 *x11,
                                                      uint64_t window_id,
                                                      const uint8_t *title_utf8,
                                                      uint64_t title_len) {
    return guarded([&]() -> int32_t {
        if (!x11 || !window_id || (!title_utf8 && title_len != 0) ||
            title_len > kMaxTitleBytes ||
            (title_utf8 && std::memchr(title_utf8, 0, static_cast<size_t>(title_len)))) {
            return fail(SC_LINUX_MEDIA_INVALID_V1, "invalid window title parameters");
        }
        std::lock_guard<std::mutex> lock(x11->mutex);
        const Window window = static_cast<Window>(window_id);
        if (x11->windows.find(window) == x11->windows.end()) {
            return fail(SC_LINUX_MEDIA_INVALID_V1, "window does not belong to this X11 context");
        }
        const int32_t status = set_window_title(x11, window, title_utf8, title_len);
        if (status == SC_LINUX_MEDIA_OK_V1) XFlush(x11->display);
        return status;
    });
}

extern "C" int32_t sc_linux_x11_window_set_status_v1(ScLinuxX11V1 *x11,
                                                       uint64_t window_id,
                                                       const uint8_t *status_utf8,
                                                       uint64_t status_len) {
    return guarded([&]() -> int32_t {
        if (!x11 || !window_id || (!status_utf8 && status_len != 0) ||
            status_len > kMaxStatusBytes ||
            (status_utf8 && std::memchr(status_utf8, 0, static_cast<size_t>(status_len)))) {
            return fail(SC_LINUX_MEDIA_INVALID_V1, "invalid window status parameters");
        }
        std::lock_guard<std::mutex> lock(x11->mutex);
        const Window window = static_cast<Window>(window_id);
        auto found = x11->windows.find(window);
        if (found == x11->windows.end()) {
            return fail(SC_LINUX_MEDIA_INVALID_V1, "window does not belong to this X11 context");
        }
        const int32_t resized = found->second.refresh_size();
        if (resized != SC_LINUX_MEDIA_OK_V1) return resized;
        found->second.set_status(status_utf8, static_cast<size_t>(status_len));
        return SC_LINUX_MEDIA_OK_V1;
    });
}

extern "C" int32_t sc_linux_x11_window_destroy_v1(ScLinuxX11V1 *x11,
                                                    uint64_t window_id) {
    return guarded([&]() -> int32_t {
        if (!x11 || !window_id) return fail(SC_LINUX_MEDIA_INVALID_V1, "invalid X11 window handle");
        std::lock_guard<std::mutex> lock(x11->mutex);
        const Window window = static_cast<Window>(window_id);
        auto found = x11->windows.find(window);
        if (found == x11->windows.end()) {
            return fail(SC_LINUX_MEDIA_INVALID_V1, "window does not belong to this X11 context");
        }
        XDestroyWindow(x11->display, window);
        x11->windows.erase(found);
        XFlush(x11->display);
        return SC_LINUX_MEDIA_OK_V1;
    });
}

extern "C" int32_t sc_linux_x11_poll_event_v1(ScLinuxX11V1 *x11,
                                                ScLinuxX11EventV1 *out_event) {
    return guarded([&]() -> int32_t {
        if (!x11 || !out_event) return fail(SC_LINUX_MEDIA_INVALID_V1, "invalid X11 event arguments");
        std::memset(out_event, 0, sizeof(*out_event));
        std::lock_guard<std::mutex> lock(x11->mutex);
        while (XPending(x11->display) > 0) {
            XEvent event = {};
            XNextEvent(x11->display, &event);
            Window window = None;
            if (event.type == ClientMessage) window = event.xclient.window;
            else if (event.type == KeyPress) window = event.xkey.window;
            else if (event.type == ConfigureNotify) window = event.xconfigure.window;
            else if (event.type == Expose) window = event.xexpose.window;
            else continue;
            auto found = x11->windows.find(window);
            if (found == x11->windows.end()) continue;
            if (event.type == Expose) {
                if (event.xexpose.count == 0) found->second.repaint();
                continue;
            }
            out_event->window_id = static_cast<uint64_t>(window);
            if (event.type == ClientMessage &&
                static_cast<Atom>(event.xclient.data.l[0]) == x11->wm_delete) {
                out_event->kind = SC_LINUX_X11_CLOSE_V1;
                return SC_LINUX_MEDIA_OK_V1;
            }
            if (event.type == KeyPress) {
                out_event->kind = SC_LINUX_X11_KEY_V1;
                out_event->key_sym = static_cast<uint64_t>(XLookupKeysym(&event.xkey, 0));
                return SC_LINUX_MEDIA_OK_V1;
            }
            if (event.type == ConfigureNotify && event.xconfigure.width > 0 &&
                event.xconfigure.height > 0) {
                const int32_t resized = found->second.refresh_size();
                if (resized != SC_LINUX_MEDIA_OK_V1) return resized;
                out_event->kind = SC_LINUX_X11_RESIZE_V1;
                out_event->width = static_cast<uint32_t>(event.xconfigure.width);
                out_event->height = static_cast<uint32_t>(event.xconfigure.height);
                return SC_LINUX_MEDIA_OK_V1;
            }
        }
        return SC_LINUX_MEDIA_AGAIN_V1;
    });
}

extern "C" int32_t sc_linux_x11_capture_bgra_v1(ScLinuxX11V1 *x11,
                                                  uint64_t window_id,
                                                  ScLinuxBgraFrameV1 *out_frame) {
    return guarded([&]() -> int32_t {
        if (!x11 || !window_id || !out_frame) {
            return fail(SC_LINUX_MEDIA_INVALID_V1, "invalid X11 capture arguments");
        }
        std::memset(out_frame, 0, sizeof(*out_frame));
        std::lock_guard<std::mutex> lock(x11->mutex);
        if (!x11->display) return fail(SC_LINUX_MEDIA_ERROR_V1, "X11 display is closed");
        const Window window = static_cast<Window>(window_id);
        if (window == RootWindow(x11->display, x11->screen)) {
            return fail(SC_LINUX_MEDIA_INVALID_V1, "root-window capture is not allowed");
        }
        XWindowAttributes attributes = {};
        XImage *image = nullptr;
        {
            ScopedXErrorTrap error_trap(x11->display);
            const Status attributes_ok = XGetWindowAttributes(x11->display, window, &attributes);
            if (error_trap.error_code() != 0) return sc_linux_x11_internal::fail_target_x_error(error_trap.error_code());
            if (!attributes_ok || attributes.map_state != IsViewable ||
                attributes.width <= 0 || attributes.height <= 0) {
                return fail(SC_LINUX_MEDIA_ERROR_V1, "target X11 window is not mapped and viewable");
            }
            const uint32_t width = static_cast<uint32_t>(attributes.width);
            const uint32_t height = static_cast<uint32_t>(attributes.height);
            const uint64_t size = static_cast<uint64_t>(width) * height * 4u;
            if (width > sc_linux_media::kMaxDimension || height > sc_linux_media::kMaxDimension ||
                size > sc_linux_media::kMaxFrameBytes) {
                return fail(SC_LINUX_MEDIA_INVALID_V1, "target X11 window exceeds capture bounds");
            }
            if (!is_rgb_visual(attributes.visual)) {
                return fail(SC_LINUX_MEDIA_UNSUPPORTED_V1, "target X11 visual is not RGB");
            }
            image = XGetImage(x11->display, window, 0, 0, width, height, AllPlanes, ZPixmap);
            if (error_trap.error_code() != 0) {
                if (image) XDestroyImage(image);
                return sc_linux_x11_internal::fail_target_x_error(error_trap.error_code());
            }
            if (!image) return fail(SC_LINUX_MEDIA_ERROR_V1, "XGetImage failed for the selected window");
        }
        const uint32_t width = static_cast<uint32_t>(attributes.width);
        const uint32_t height = static_cast<uint32_t>(attributes.height);
        const uint64_t stride = static_cast<uint64_t>(width) * 4u;
        const uint64_t size = stride * height;
        uint8_t *pixels = sc_linux_media::allocate_sensitive(static_cast<size_t>(size));
        if (!pixels) {
            if (image->data && image->bytes_per_line > 0)
                sc_linux_media::wipe_bytes(image->data,
                    static_cast<size_t>(image->bytes_per_line) * image->height);
            XDestroyImage(image);
            return fail(SC_LINUX_MEDIA_ERROR_V1, "could not allocate bounded capture frame");
        }
        for (uint32_t y = 0; y < height; ++y) {
            uint8_t *row = pixels + static_cast<size_t>(y) * static_cast<size_t>(stride);
            for (uint32_t x = 0; x < width; ++x) {
                const unsigned long value = XGetPixel(image, static_cast<int>(x), static_cast<int>(y));
                row[x * 4u + 0u] = static_cast<uint8_t>(component_from_pixel(value, attributes.visual->blue_mask));
                row[x * 4u + 1u] = static_cast<uint8_t>(component_from_pixel(value, attributes.visual->green_mask));
                row[x * 4u + 2u] = static_cast<uint8_t>(component_from_pixel(value, attributes.visual->red_mask));
                row[x * 4u + 3u] = 255;
            }
        }
        if (image->data && image->bytes_per_line > 0)
            sc_linux_media::wipe_bytes(image->data,
                static_cast<size_t>(image->bytes_per_line) * image->height);
        XDestroyImage(image);
        out_frame->data = pixels;
        out_frame->size = size;
        out_frame->width = width;
        out_frame->height = height;
        out_frame->stride = static_cast<uint32_t>(stride);
        out_frame->captured_monotonic_ns = sc_linux_media::monotonic_ns();
        return SC_LINUX_MEDIA_OK_V1;
    });
}

extern "C" int32_t sc_linux_x11_present_bgra_v1(ScLinuxX11V1 *x11,
                                                  uint64_t window_id,
                                                  const ScLinuxBgraFrameV1 *frame) {
    return guarded([&]() -> int32_t {
        const int32_t valid = sc_linux_media::validate_bgra_frame(frame);
        if (valid != SC_LINUX_MEDIA_OK_V1) return valid;
        if (!x11 || !window_id) return fail(SC_LINUX_MEDIA_INVALID_V1, "invalid X11 presentation arguments");
        std::lock_guard<std::mutex> lock(x11->mutex);
        const Window window = static_cast<Window>(window_id);
        auto found = x11->windows.find(window);
        if (found == x11->windows.end()) {
            return fail(SC_LINUX_MEDIA_INVALID_V1, "presentation target is not owned by this X11 context");
        }
        XWindowAttributes attributes = {};
        if (!XGetWindowAttributes(x11->display, window, &attributes) ||
            attributes.width <= 0 || attributes.height <= 0 || !is_rgb_visual(attributes.visual)) {
            return fail(SC_LINUX_MEDIA_ERROR_V1, "receiver window has no usable RGB drawable");
        }
        return found->second.present(attributes, *frame);
    });
}
