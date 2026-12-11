#include "x11_presentation.hpp"
#include "x11_error_trap.hpp"

#include <X11/Xutil.h>

extern "C" {
#include <libswscale/swscale.h>
}

#include <algorithm>
#include <cmath>
#include <memory>

using sc_linux_media::fail;

namespace sc_linux_x11_internal {
namespace {
uint32_t bar_height(uint32_t height) {
    return height > 32 ? 32u : 0u;
}

unsigned long component_to_pixel(uint8_t value, unsigned long mask) {
    if (!mask) return 0;
    const unsigned int shift = static_cast<unsigned int>(__builtin_ctzl(mask));
    const unsigned long maximum = mask >> shift;
    if (!maximum || (maximum & (maximum + 1ul)) != 0) return 0;
    return (((static_cast<unsigned long>(value) * maximum + 127ul) / 255ul) << shift) & mask;
}

bool accepts_bgra(const XImage &image, uint32_t stride) {
    return image.depth == 24 && image.bits_per_pixel == 32 && image.byte_order == LSBFirst &&
           image.red_mask == 0xff0000 && image.green_mask == 0xff00 && image.blue_mask == 0xff &&
           image.bytes_per_line == static_cast<int>(stride);
}

struct ReleaseImage {
    void operator()(XImage *image) const {
        // The pixels are borrowed from the caller or a wiped temporary, never owned by Xlib.
        image->data = nullptr;
        XDestroyImage(image);
    }
};

using Pixels = std::unique_ptr<uint8_t, decltype(&sc_linux_media::free_sensitive)>;
}

WindowSurface::WindowSurface(Display *display, Window window, XFontStruct *font)
    : display_(display), window_(window), font_(font) {
    XGCValues values = {};
    values.graphics_exposures = False;
    gc_ = XCreateGC(display_, window_, GCGraphicsExposures, &values);
}

WindowSurface::~WindowSurface() {
    if (canvas_) XFreePixmap(display_, canvas_);
    if (gc_) XFreeGC(display_, gc_);
    if (scale_) sws_freeContext(scale_);
}

int32_t WindowSurface::resize(uint32_t width, uint32_t height) {
    if (!gc_) return fail(SC_LINUX_MEDIA_ERROR_V1, "XCreateGC failed");
    if (!width || !height || width > sc_linux_media::kMaxDimension ||
        height > sc_linux_media::kMaxDimension ||
        static_cast<uint64_t>(width) * height * 4 > sc_linux_media::kMaxFrameBytes) {
        return fail(SC_LINUX_MEDIA_INVALID_V1, "X11 presentation surface exceeds bounds");
    }
    if (width == width_ && height == height_) return SC_LINUX_MEDIA_OK_V1;

    Pixmap next;
    {
        // XCreatePixmap can return an ID before the server reports an allocation failure.
        ScopedXErrorTrap trap(display_, NextRequest(display_));
        next = XCreatePixmap(display_, window_, width, height, DefaultDepth(display_, DefaultScreen(display_)));
        XSync(display_, False);
        if (!next || trap.error_code()) {
            return fail(SC_LINUX_MEDIA_ERROR_V1, "could not allocate X11 presentation pixmap");
        }
    }
    XSetForeground(display_, gc_, BlackPixel(display_, DefaultScreen(display_)));
    XFillRectangle(display_, next, gc_, 0, 0, width, height);
    if (canvas_) {
        // Preserve the center of the last drawable while waiting for a new, fitted frame.
        // Keep status pixels out of the image even across the tiny-window threshold.
        const uint32_t old_bar = bar_height(height_);
        const uint32_t new_bar = bar_height(height);
        const uint32_t overlap_w = std::min(width_, width);
        const uint32_t overlap_h = std::min(height_ - old_bar, height - new_bar);
        XCopyArea(display_, canvas_, next, gc_, (width_ - overlap_w) / 2,
                  old_bar + (height_ - old_bar - overlap_h) / 2, overlap_w, overlap_h,
                  (width - overlap_w) / 2, new_bar + (height - new_bar - overlap_h) / 2);
        XFreePixmap(display_, canvas_);
    }
    canvas_ = next;
    width_ = width;
    height_ = height;
    video_width_ = video_height_ = 0;
    draw_status();
    return SC_LINUX_MEDIA_OK_V1;
}

int32_t WindowSurface::refresh_size() {
    // ConfigureNotify can predate a newer frame or even a complete shrink/grow cycle.
    // Applying stale dimensions here would crop the already updated pixmap.
    XWindowAttributes attributes = {};
    if (!XGetWindowAttributes(display_, window_, &attributes)) {
        return fail(SC_LINUX_MEDIA_ERROR_V1, "could not query X11 presentation geometry");
    }
    if (attributes.width == static_cast<int>(width_) && attributes.height == static_cast<int>(height_)) {
        return SC_LINUX_MEDIA_OK_V1;
    }
    const int32_t result = resize(attributes.width, attributes.height);
    if (result == SC_LINUX_MEDIA_OK_V1) repaint();
    return result;
}

void WindowSurface::draw_status() const {
    const uint32_t bar = bar_height(height_);
    if (!bar) return;
    XSetForeground(display_, gc_, BlackPixel(display_, DefaultScreen(display_)));
    XFillRectangle(display_, canvas_, gc_, 0, 0, width_, bar);
    if (!font_ || status_.empty()) return;
    XSetForeground(display_, gc_, WhitePixel(display_, DefaultScreen(display_)));
    XSetFont(display_, gc_, font_->fid);
    XDrawString(display_, canvas_, gc_, 8, 21, status_.data(), static_cast<int>(status_.size()));
}

void WindowSurface::set_status(const uint8_t *bytes, size_t length) {
    status_.clear();
    for (size_t i = 0; i < std::min<size_t>(length, 256); ++i) {
        const auto ch = bytes[i];
        status_.push_back(ch >= 32 && ch < 127 ? static_cast<char>(ch) : '?');
    }
    draw_status();
    if (bar_height(height_)) copy_to_window(bar_height(height_));
}

void WindowSurface::copy_to_window(uint32_t height) const {
    // Xlib may split an XPutImage into many requests. Only this complete copy is visible.
    XCopyArea(display_, canvas_, window_, gc_, 0, 0, width_, height, 0, 0);
    XFlush(display_);
}

void WindowSurface::repaint() const {
    copy_to_window(height_);
}

int32_t WindowSurface::present(const XWindowAttributes &attributes, const ScLinuxBgraFrameV1 &frame) {
    const int32_t resized = resize(attributes.width, attributes.height);
    if (resized != SC_LINUX_MEDIA_OK_V1) return resized;
    const uint32_t bar = bar_height(height_);
    const uint32_t content_height = height_ - bar;
    const double factor = std::min(static_cast<double>(width_) / frame.width,
                                   static_cast<double>(content_height) / frame.height);
    const uint32_t width = std::clamp<uint32_t>(std::llround(frame.width * factor), 1u, width_);
    const uint32_t height = std::clamp<uint32_t>(std::llround(frame.height * factor), 1u, content_height);
    uint8_t *pixels = frame.data;
    uint32_t stride = frame.stride;
    Pixels scaled(nullptr, sc_linux_media::free_sensitive);
    if (width != frame.width || height != frame.height) {
        stride = width * 4u;
        scaled.reset(sc_linux_media::allocate_sensitive(static_cast<size_t>(stride) * height));
        if (!scaled) return fail(SC_LINUX_MEDIA_ERROR_V1, "could not allocate scaled presentation frame");
        scale_ = sws_getCachedContext(scale_, frame.width, frame.height, AV_PIX_FMT_BGRA,
                                     width, height, AV_PIX_FMT_BGRA, SWS_BILINEAR, nullptr, nullptr, nullptr);
        if (!scale_) return fail(SC_LINUX_MEDIA_ERROR_V1, "could not configure BGRA letterbox scaling");
        const uint8_t *source[4] = {frame.data, nullptr, nullptr, nullptr};
        const int source_stride[4] = {static_cast<int>(frame.stride), 0, 0, 0};
        uint8_t *destination[4] = {scaled.get(), nullptr, nullptr, nullptr};
        const int destination_stride[4] = {static_cast<int>(stride), 0, 0, 0};
        if (sws_scale(scale_, source, source_stride, 0, frame.height,
                      destination, destination_stride) != static_cast<int>(height)) {
            return fail(SC_LINUX_MEDIA_ERROR_V1, "BGRA presentation scaling failed");
        }
        pixels = scaled.get();
    }

    Pixels packed(nullptr, sc_linux_media::free_sensitive);
    std::unique_ptr<XImage, ReleaseImage> image(XCreateImage(display_, attributes.visual,
        attributes.depth, ZPixmap, 0, nullptr, width, height, 32, 0));
    if (!image || image->bytes_per_line <= 0) {
        return fail(SC_LINUX_MEDIA_ERROR_V1, "XCreateImage failed for receiver window");
    }
    if (accepts_bgra(*image, stride)) {
        image->data = reinterpret_cast<char *>(pixels);
    } else {
        packed.reset(sc_linux_media::allocate_sensitive(static_cast<size_t>(image->bytes_per_line) * height));
        if (!packed) return fail(SC_LINUX_MEDIA_ERROR_V1, "could not allocate X11 render image");
        image->data = reinterpret_cast<char *>(packed.get());
        for (uint32_t y = 0; y < height; ++y) {
            const uint8_t *row = pixels + static_cast<size_t>(y) * stride;
            for (uint32_t x = 0; x < width; ++x) {
                const uint8_t *pixel = row + x * 4u;
                XPutPixel(image.get(), x, y, component_to_pixel(pixel[2], image->red_mask) |
                                            component_to_pixel(pixel[1], image->green_mask) |
                                            component_to_pixel(pixel[0], image->blue_mask));
            }
        }
    }

    // Erase old letterboxing only when the fitted content rectangle changes.
    if ((width != video_width_ || height != video_height_) &&
        (width != width_ || height != content_height)) {
        XSetForeground(display_, gc_, BlackPixel(display_, DefaultScreen(display_)));
        XFillRectangle(display_, canvas_, gc_, 0, bar, width_, content_height);
    }
    XPutImage(display_, canvas_, gc_, image.get(), 0, 0, (width_ - width) / 2,
              bar + (content_height - height) / 2, width, height);
    video_width_ = width;
    video_height_ = height;
    repaint();
    return SC_LINUX_MEDIA_OK_V1;
}
}
