#pragma once

#include <cstddef>
#include <cstdint>
#include <utility>
#include <vector>

namespace superconnect {

// Normalize one complete encoder output before adding parameter sets. A codec
// configuration is retained for all subsequent IDRs in this encoder generation.
class SourceAvcAccessUnit final {
public:
    enum class Result { Invalid, Configuration, Frame };
    static constexpr std::size_t kLimit = 16U * 1024U * 1024U;

    Result annexB(const uint8_t* data, std::size_t size, bool config, bool keyframe,
                  std::vector<uint8_t>& output) {
        output.clear();
        if (!data || !size || size > kLimit) return Result::Invalid;
        bool picture = false, idr = false;
        std::vector<uint8_t> sps, pps, extensions;
        std::size_t total = 0;
        const Format format = detect(data, size, config);
        const bool valid = each(data, size, format, [&](const uint8_t* nal, std::size_t length) {
            const unsigned type = nal[0] & 31U;
            if ((nal[0] & 128U) || type == 0 || type >= 24) return false;
            if (type == 7 || type == 8 || type == 13) {
                // A parameter set after a picture cannot describe that picture.
                // Reject the whole buffer before publishing or replacing cached sets.
                if (picture || length > 65535) return false;
                if (type == 13) append(nal, length, extensions);
                else (type == 7 ? sps : pps).assign(nal, nal + length);
            }
            picture |= type >= 1 && type <= 5;
            idr |= type == 5;
            return account(length, total);
        });
        if (!valid || idr != keyframe) return Result::Invalid;
        const auto& activeSps = sps.empty() ? sps_ : sps;
        const auto& activePps = pps.empty() ? pps_ : pps;
        if (idr && (activeSps.empty() || activePps.empty())) return Result::Invalid;
        if (picture) {
            if (idr && ((sps.empty() && !account(activeSps.size(), total)) ||
                        (pps.empty() && !account(activePps.size(), total)))) return Result::Invalid;
            const bool reuseExtensions = idr && sps.empty() && extensions.empty();
            if (reuseExtensions) {
                if (extensions_.size() > kLimit - total) return Result::Invalid;
                total += extensions_.size();
            }
            output.reserve(total);
            if (idr && sps.empty()) append(activeSps.data(), activeSps.size(), output);
            if (reuseExtensions) output.insert(output.end(), extensions_.begin(), extensions_.end());
            // If only the SPS is in-band, put the retained PPS immediately after that SPS.
            if (idr && sps.empty() && pps.empty()) append(activePps.data(), activePps.size(), output);
            bool needsPps = idr && !sps.empty() && pps.empty();
            each(data, size, format, [&](const uint8_t* nal, std::size_t length) {
                append(nal, length, output);
                if (needsPps && (nal[0] & 31U) == 7) {
                    append(activePps.data(), activePps.size(), output);
                    needsPps = false;
                }
                return true;
            });
        }
        if (!sps.empty() || !extensions.empty()) extensions_ = std::move(extensions);
        if (!sps.empty()) sps_ = std::move(sps);
        if (!pps.empty()) pps_ = std::move(pps);
        return picture ? Result::Frame : Result::Configuration;
    }

    void reset() { sps_.clear(); pps_.clear(); extensions_.clear(); }

private:
    enum class Format { AnnexB, Length4, Configuration };
    static bool account(std::size_t length, std::size_t& total) {
        if (total > kLimit - 4 || length > kLimit - 4 - total) return false;
        total += 4 + length;
        return true;
    }
    static void append(const uint8_t* nal, std::size_t length, std::vector<uint8_t>& output) {
        output.insert(output.end(), {0, 0, 0, 1});
        output.insert(output.end(), nal, nal + length);
    }
    static std::size_t startCode(const uint8_t* data, std::size_t size) {
        if (size < 3 || data[0] || data[1]) return 0;
        if (data[2] == 1) return 3;
        return size >= 4 && data[2] == 0 && data[3] == 1 ? 4 : 0;
    }
    static Format detect(const uint8_t* data, std::size_t size, bool config) {
        if (config && data[0] == 1) return Format::Configuration;
        const std::size_t prefix = startCode(data, size);
        if (!prefix) return Format::Length4;
        // A 256..511-byte AVCC NAL also starts with 00 00 01. Prefer a complete
        // four-byte-length stream only when all length fields and headers fit.
        if (prefix == 3 && each(data, size, Format::Length4, [](const uint8_t* nal, std::size_t) {
            return !(nal[0] & 128U) && (nal[0] & 31U) > 0 && (nal[0] & 31U) < 24;
        })) return Format::Length4;
        return Format::AnnexB;
    }
    template<typename Visit>
    static bool each(const uint8_t* data, std::size_t size, Format format, Visit visit) {
        std::size_t offset = 0;
        auto sized = [&](unsigned width, unsigned type) {
            if (size - offset < width) return false;
            std::size_t length = 0;
            for (unsigned i = 0; i < width; ++i) length = (length << 8) | data[offset++];
            if (!length || length > size - offset) return false;
            if (type && (data[offset] & 31U) != type) return false;
            if (!visit(data + offset, length)) return false;
            offset += length;
            return true;
        };
        if (format == Format::Configuration) {
            if (size < 7 || (data[4] & 3U) != 3U) return false;
            offset = 6;
            const unsigned sps = data[5] & 31U;
            for (unsigned i = 0; i < sps; ++i) if (!sized(2, 7)) return false;
            if (offset == size) return false;
            const unsigned pps = data[offset++];
            for (unsigned i = 0; i < pps; ++i) if (!sized(2, 8)) return false;
            if (!sps && !pps) return false;
            if (offset == size) return true;
            // AVCDecoderConfigurationRecord optional high-profile extension.
            const unsigned profile = data[1];
            if (profile != 100 && profile != 110 && profile != 122 && profile != 144) return false;
            if (size - offset < 4 || (data[offset] & 0xfcU) != 0xfcU ||
                (data[offset + 1] & 0xf8U) != 0xf8U || (data[offset + 2] & 0xf8U) != 0xf8U ||
                (data[offset + 1] & 7U) > 4 || (data[offset + 2] & 7U) > 4) return false;
            offset += 3;
            const unsigned count = data[offset++];
            for (unsigned i = 0; i < count; ++i) if (!sized(2, 13)) return false;
            return offset == size;
        }
        while (offset < size) {
            if (format == Format::Length4) {
                if (!sized(4, 0)) return false;
            } else {
                const std::size_t prefix = startCode(data + offset, size - offset);
                if (!prefix) return false;
                const std::size_t begin = offset + prefix;
                offset = begin;
                while (offset < size && !startCode(data + offset, size - offset)) ++offset;
                if (offset == begin || !visit(data + begin, offset - begin)) return false;
            }
        }
        return true;
    }

    std::vector<uint8_t> sps_, pps_, extensions_;
};

} // namespace superconnect
