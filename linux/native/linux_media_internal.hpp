#ifndef SUPERCONNECT_LINUX_MEDIA_INTERNAL_HPP
#define SUPERCONNECT_LINUX_MEDIA_INTERNAL_HPP

#include "superconnect_linux_media_v1.h"

#include <cstddef>
#include <cstdint>
#include <exception>
#include <utility>

namespace sc_linux_media {
constexpr uint32_t kMaxDimension = 8192;
constexpr uint64_t kMaxFrameBytes = 64ull * 1024ull * 1024ull;
constexpr uint64_t kMaxPacketBytes = 16ull * 1024ull * 1024ull;

void clear_error() noexcept;
void set_error(const char *message) noexcept;
int32_t fail(int32_t code, const char *message) noexcept;
int32_t fail_av(int32_t av_code, const char *operation) noexcept;
uint8_t *allocate_sensitive(size_t size) noexcept;
void free_sensitive(uint8_t *data) noexcept;
void wipe_bytes(void *data, size_t size) noexcept;
int32_t validate_bgra_frame(const ScLinuxBgraFrameV1 *frame) noexcept;
uint64_t monotonic_ns() noexcept;

template <typename Function>
int32_t guarded(Function &&function) noexcept {
    clear_error();
    try {
        return std::forward<Function>(function)();
    } catch (const std::exception &error) {
        return fail(SC_LINUX_MEDIA_ERROR_V1, error.what());
    } catch (...) {
        return fail(SC_LINUX_MEDIA_ERROR_V1, "unexpected native exception");
    }
}
}

#endif
