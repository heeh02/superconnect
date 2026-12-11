#include "linux_media_internal.hpp"

extern "C" {
#include <libavutil/error.h>
}

#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <ctime>
#include <limits>

namespace {
constexpr uint64_t kAllocationMagic = 0x53434d4544494131ull;
struct AllocationHeader {
    uint64_t magic;
    uint64_t size;
};
thread_local char last_error[512] = {};
}

namespace sc_linux_media {
void clear_error() noexcept {
    last_error[0] = '\0';
}

void set_error(const char *message) noexcept {
    if (!message) {
        last_error[0] = '\0';
        return;
    }
    std::snprintf(last_error, sizeof(last_error), "%s", message);
}

int32_t fail(int32_t code, const char *message) noexcept {
    set_error(message);
    return code;
}

int32_t fail_av(int32_t av_code, const char *operation) noexcept {
    char detail[AV_ERROR_MAX_STRING_SIZE] = {};
    char message[512] = {};
    if (av_strerror(av_code, detail, sizeof(detail)) < 0) {
        std::snprintf(detail, sizeof(detail), "FFmpeg error %d", av_code);
    }
    std::snprintf(message, sizeof(message), "%s: %s", operation, detail);
    return fail(SC_LINUX_MEDIA_ERROR_V1, message);
}

void wipe_bytes(void *data, size_t size) noexcept {
    volatile uint8_t *bytes = static_cast<volatile uint8_t *>(data);
    while (bytes && size--) {
        *bytes++ = 0;
    }
}

uint8_t *allocate_sensitive(size_t size) noexcept {
    if (size == 0 || size > kMaxFrameBytes ||
        size > std::numeric_limits<size_t>::max() - sizeof(AllocationHeader)) {
        return nullptr;
    }
    auto *header = static_cast<AllocationHeader *>(std::malloc(sizeof(AllocationHeader) + size));
    if (!header) {
        return nullptr;
    }
    header->magic = kAllocationMagic;
    header->size = size;
    auto *data = reinterpret_cast<uint8_t *>(header + 1);
    std::memset(data, 0, size);
    return data;
}

void free_sensitive(uint8_t *data) noexcept {
    if (!data) {
        return;
    }
    auto *header = reinterpret_cast<AllocationHeader *>(data) - 1;
    if (header->magic != kAllocationMagic || header->size > kMaxFrameBytes) {
        return;
    }
    wipe_bytes(data, static_cast<size_t>(header->size));
    wipe_bytes(header, sizeof(*header));
    std::free(header);
}

int32_t validate_bgra_frame(const ScLinuxBgraFrameV1 *frame) noexcept {
    if (!frame || !frame->data || frame->width == 0 || frame->height == 0 ||
        frame->width > kMaxDimension || frame->height > kMaxDimension) {
        return fail(SC_LINUX_MEDIA_INVALID_V1, "invalid BGRA frame dimensions or data");
    }
    const uint64_t minimum_stride = static_cast<uint64_t>(frame->width) * 4u;
    const uint64_t required = static_cast<uint64_t>(frame->stride) * frame->height;
    if (frame->stride < minimum_stride || required > kMaxFrameBytes ||
        frame->size < required || frame->size > kMaxFrameBytes) {
        return fail(SC_LINUX_MEDIA_INVALID_V1, "BGRA frame stride or size is out of bounds");
    }
    return SC_LINUX_MEDIA_OK_V1;
}

uint64_t monotonic_ns() noexcept {
    struct timespec value = {};
    if (clock_gettime(CLOCK_MONOTONIC, &value) != 0) {
        return 0;
    }
    return static_cast<uint64_t>(value.tv_sec) * 1000000000ull +
           static_cast<uint64_t>(value.tv_nsec);
}
}

extern "C" const char *sc_linux_media_last_error_v1(void) {
    return last_error;
}

extern "C" void sc_linux_bgra_frame_free_v1(ScLinuxBgraFrameV1 *frame) {
    if (!frame) {
        return;
    }
    sc_linux_media::free_sensitive(frame->data);
    std::memset(frame, 0, sizeof(*frame));
}

extern "C" void sc_linux_h264_packet_free_v1(ScLinuxH264PacketV1 *packet) {
    if (!packet) {
        return;
    }
    sc_linux_media::free_sensitive(packet->data);
    std::memset(packet, 0, sizeof(*packet));
}
