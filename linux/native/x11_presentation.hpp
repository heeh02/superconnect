#ifndef SUPERCONNECT_X11_PRESENTATION_HPP
#define SUPERCONNECT_X11_PRESENTATION_HPP

#include "linux_media_internal.hpp"

#include <X11/Xlib.h>

#include <string>

struct SwsContext;

namespace sc_linux_x11_internal {
// Owned by the X11 context's window map. All access holds that context's mutex.
class WindowSurface {
public:
    WindowSurface(Display *display, Window window, XFontStruct *font);
    ~WindowSurface();
    WindowSurface(const WindowSurface &) = delete;
    WindowSurface &operator=(const WindowSurface &) = delete;

    int32_t resize(uint32_t width, uint32_t height);
    int32_t refresh_size();
    void repaint() const;
    void set_status(const uint8_t *bytes, size_t length);
    int32_t present(const XWindowAttributes &attributes, const ScLinuxBgraFrameV1 &frame);

private:
    void draw_status() const;
    void copy_to_window(uint32_t height) const;

    Display *display_;
    Window window_;
    XFontStruct *font_;
    std::string status_ = "Y Accept | N Reject | S or Esc Stop";
    GC gc_ = nullptr;
    Pixmap canvas_ = None;
    uint32_t width_ = 0;
    uint32_t height_ = 0;
    uint32_t video_width_ = 0;
    uint32_t video_height_ = 0;
    SwsContext *scale_ = nullptr;
};
}

#endif
