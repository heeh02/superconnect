#ifndef SUPERCONNECT_X11_ERROR_TRAP_HPP
#define SUPERCONNECT_X11_ERROR_TRAP_HPP

#include "linux_media_internal.hpp"

#include <X11/Xlib.h>

#include <atomic>
#include <mutex>
#include <thread>

namespace sc_linux_x11_internal {
// XSetErrorHandler is process-wide: serialize scopes, consume only this thread's target errors,
// and forward every other display/error to the handler that was installed before the scope.
inline std::mutex error_handler_mutex;
inline std::atomic<XErrorHandler> forward_error_handler{nullptr};
inline std::atomic<bool> error_handler_ready{true};

class ScopedXErrorTrap;
inline thread_local ScopedXErrorTrap *current_error_trap = nullptr;

inline int dispatch_x_error(Display *display, XErrorEvent *event);

inline int32_t fail_target_x_error(int error_code) {
    if (error_code == BadDrawable) {
        return sc_linux_media::fail(SC_LINUX_MEDIA_ERROR_V1,
            "selected X11 drawable disappeared (BadDrawable)");
    }
    if (error_code == BadWindow) {
        return sc_linux_media::fail(SC_LINUX_MEDIA_ERROR_V1,
            "selected X11 window disappeared (BadWindow)");
    }
    return sc_linux_media::fail(SC_LINUX_MEDIA_ERROR_V1, "X11 target capture failed");
}

class ScopedXErrorTrap {
public:
    explicit ScopedXErrorTrap(Display *display, unsigned long pixmap_request = 0)
        : lock_(error_handler_mutex), display_(display), previous_tls_(current_error_trap),
          pixmap_request_(pixmap_request) {
        error_handler_ready.store(false, std::memory_order_release);
        previous_handler_ = XSetErrorHandler(dispatch_x_error);
        forward_error_handler.store(previous_handler_, std::memory_order_release);
        current_error_trap = this;
        error_handler_ready.store(true, std::memory_order_release);
    }

    ~ScopedXErrorTrap() {
        current_error_trap = previous_tls_;
        error_handler_ready.store(false, std::memory_order_release);
        XSetErrorHandler(previous_handler_);
        forward_error_handler.store(previous_handler_, std::memory_order_release);
        error_handler_ready.store(true, std::memory_order_release);
    }

    bool consume(Display *display, XErrorEvent *event) {
        if (display != display_) return false;
        if (pixmap_request_) {
            if (event->serial != pixmap_request_ || event->error_code != BadAlloc) return false;
        } else if (event->error_code != BadWindow && event->error_code != BadDrawable) {
            return false;
        }
        error_code_ = event->error_code;
        return true;
    }

    int error_code() const { return error_code_; }

private:
    std::unique_lock<std::mutex> lock_;
    Display *display_;
    ScopedXErrorTrap *previous_tls_;
    unsigned long pixmap_request_;
    XErrorHandler previous_handler_ = nullptr;
    int error_code_ = 0;
};

inline int dispatch_x_error(Display *display, XErrorEvent *event) {
    if (current_error_trap && current_error_trap->consume(display, event)) return 0;
    while (!error_handler_ready.load(std::memory_order_acquire)) std::this_thread::yield();
    XErrorHandler previous = forward_error_handler.load(std::memory_order_acquire);
    return previous ? previous(display, event) : 0;
}
}

#endif
