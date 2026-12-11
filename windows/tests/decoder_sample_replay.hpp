#pragma once

#include "win/mf_video_decoder.hpp"
#include <bcrypt.h>
#include <array>
#include <charconv>
#include <filesystem>
#include <fstream>
#include <iostream>
#include <map>
#include <regex>
#include <sstream>
#include <stdexcept>
#include <string>
#include <vector>
#include "decoder_sample_mft_diagnostic.hpp"

namespace decoder_sample_replay {

inline void check(bool condition, const char* message) {
    if (!condition) throw std::runtime_error(message);
}

inline std::string read(const std::filesystem::path& file, std::size_t limit) {
    const auto size = std::filesystem::file_size(file);
    check(size > 0 && size <= limit, "sample file size invalid");
    std::ifstream stream(file, std::ios::binary);
    check(stream.good(), "cannot open sample file");
    std::string bytes(static_cast<std::size_t>(size), '\0');
    stream.read(bytes.data(), static_cast<std::streamsize>(size));
    check(stream.good(), "sample read incomplete");
    return bytes;
}

inline std::uint64_t number(std::string_view text) {
    std::uint64_t result = 0;
    const auto parsed = std::from_chars(text.data(), text.data() + text.size(), result);
    check(parsed.ec == std::errc{} && parsed.ptr == text.data() + text.size(),
          "manifest integer invalid");
    return result;
}

// Operator-owned replay metadata only; this is not a product wire/config parser.
inline std::string config_field(const std::string& json, const char* key) {
    const std::regex pattern(std::string("\"") + key
        + "\"\\s*:\\s*(\"[^\"]*\"|[0-9]+|true|false)");
    auto it = std::sregex_iterator(json.begin(), json.end(), pattern);
    check(it != std::sregex_iterator{}, "config field missing");
    const auto value = (*it)[1].str();
    check(++it == std::sregex_iterator{}, "config field duplicated");
    return value;
}

inline std::vector<std::string> columns(std::string line) {
    if (!line.empty() && line.back() == '\r') line.pop_back();
    std::vector<std::string> result;
    std::string value;
    bool quoted = false;
    for (std::size_t index = 0; index < line.size(); ++index) {
        const char byte = line[index];
        if (byte == '"') {
            if (quoted && index + 1 < line.size() && line[index + 1] == '"') {
                value.push_back('"');
                ++index;
            } else {
                quoted = !quoted;
            }
        } else if (byte == ',' && !quoted) {
            result.push_back(std::move(value));
            value.clear();
        } else {
            value.push_back(byte);
        }
    }
    check(!quoted, "unterminated quoted CSV field");
    result.push_back(std::move(value));
    return result;
}

inline std::filesystem::path config_file(const std::filesystem::path& directory) {
    const auto canonical = directory / "video-config.payload";
    return std::filesystem::exists(canonical) ? canonical : directory / "config.json";
}

inline std::string sha256(const std::string& bytes) {
    std::array<unsigned char, 32> hash{};
    check(BCryptHash(BCRYPT_SHA256_ALG_HANDLE, nullptr, 0,
        reinterpret_cast<PUCHAR>(const_cast<char*>(bytes.data())),
        static_cast<ULONG>(bytes.size()), hash.data(), static_cast<ULONG>(hash.size())) >= 0,
        "sample SHA256 failed");
    constexpr char digits[] = "0123456789abcdef";
    std::string encoded;
    for (auto byte : hash) { encoded += digits[byte >> 4]; encoded += digits[byte & 15]; }
    return encoded;
}

struct AccessUnit {
    std::uint64_t order;
    std::uint64_t frameId;
    std::uint64_t epoch;
    bool keyframe;
    std::string bytes;
};

inline std::vector<AccessUnit> load(const std::filesystem::path& directory) {
    std::istringstream manifest(read(directory / "frames.csv", 256 * 1024));
    std::string line;
    check(static_cast<bool>(std::getline(manifest, line)), "empty manifest");
    const auto header = columns(line);
    std::map<std::string, std::size_t> fields;
    for (std::size_t i = 0; i < header.size(); ++i)
        check(fields.emplace(header[i], i).second, "duplicate manifest column");
    for (const auto* key : {"order", "file", "sourceFrameId", "streamEpoch", "keyframe", "length", "sha256"})
        check(fields.contains(key), "required manifest column missing");
    std::vector<AccessUnit> frames;
    std::size_t total = 0;
    while (std::getline(manifest, line)) {
        if (line.empty() || line == "\r") continue;
        check(frames.size() < 256, "replay exceeds 256 AU bound");
        const auto values = columns(line);
        check(values.size() == header.size(), "manifest column count mismatch");
        const auto get = [&](const char* key) -> const std::string& { return values[fields.at(key)]; };
        const auto filename = std::filesystem::path(get("file"));
        check(filename == filename.filename() && filename != "." && filename != "..",
              "AU filename must be a basename");
        auto bytes = read(directory / filename, 16 * 1024 * 1024);
        total += bytes.size();
        check(total <= 128 * 1024 * 1024, "replay byte bound exceeded");
        check(bytes.size() == number(get("length")) && sha256(bytes) == get("sha256"),
              "AU length/hash mismatch");
        const auto key = get("keyframe");
        check(key == "0" || key == "1" || key == "false" || key == "true", "keyframe invalid");
        AccessUnit frame{number(get("order")), number(get("sourceFrameId")),
            number(get("streamEpoch")), key == "1" || key == "true", std::move(bytes)};
        check(frame.frameId != 0 && frame.epoch != 0, "missing real frame identity");
        check(frames.empty() || frame.order > frames.back().order, "manifest order must increase");
        check(frames.empty() || frame.epoch == frames.front().epoch,
              "epoch change requires a separate config/replay segment");
        frames.push_back(std::move(frame));
    }
    check(!frames.empty() && frames.front().keyframe, "capture must begin at a complete IDR");
    return frames;
}

inline bool replay(const char* pathName, ID3D11Device* device,
                   const superconnect::VideoConfig& config, const std::vector<AccessUnit>& frames) {
    std::size_t accepted = 0, output = 0, delivered = 0, submittedOK = 0;
    std::size_t textures = 0, memories = 0;
    bool identitiesMatch = true;
    const auto factLine = [&](const char* stage, const superconnect::DecoderFrameFact& fact) {
        std::cout << "path=" << pathName << " stage=" << stage
                  << " frameId=" << fact.sourceFrameId << " epoch=" << fact.streamEpoch << '\n';
    };
    superconnect::MfVideoDecoder decoder(
        [&](ID3D11Texture2D* texture, UINT, const superconnect::DecoderFrameFact& fact) {
            if (!texture) return false;
            ++textures; ++delivered; factLine("texture", fact); return true;
        },
        [&](std::vector<std::uint8_t> pixels, const superconnect::DecoderFrameFact& fact) {
            if (pixels.size() != static_cast<std::size_t>(config.width) * config.height * 3 / 2) return false;
            ++memories; ++delivered; factLine("memory", fact); return true;
        },
        [&](const superconnect::DecoderFrameFact& fact) { ++accepted; factLine("accepted", fact); },
        [&](const superconnect::DecoderFrameFact& fact) {
            identitiesMatch = identitiesMatch && output < frames.size()
                && fact.sourceFrameId == frames[output].frameId && fact.streamEpoch == frames[output].epoch;
            ++output; factLine("output", fact);
        },
        {});
    const bool configured = decoder.configure(config, device);
    std::cout << "path=" << pathName << " configured=" << configured << '\n';
    if (!configured) return false;
    for (const auto& frame : frames) {
        superconnect::DecoderFrameFact fact;
        // Local replay generation only; source identities remain the captured values.
        fact.sessionGeneration = 1; fact.generation = 1;
        fact.sourceFrameId = frame.frameId; fact.streamEpoch = frame.epoch;
        fact.anchor = frame.keyframe;
        const bool ok = decoder.submit(std::span(
            reinterpret_cast<const std::uint8_t*>(frame.bytes.data()), frame.bytes.size()),
            frame.keyframe, fact);
        submittedOK += ok ? 1 : 0;
        std::cout << "path=" << pathName << " stage=submit order=" << frame.order
                  << " frameId=" << frame.frameId << " epoch=" << frame.epoch
                  << " keyframe=" << frame.keyframe << " bytes=" << frame.bytes.size()
                  << " returned=" << ok << '\n';
        if (!ok) break; // Preserve the first failure; do not invent a recovery sequence.
    }
    std::cout << "path=" << pathName << " submitOK=" << submittedOK << " accepted=" << accepted
              << " output=" << output << " delivered=" << delivered << " textures=" << textures
              << " memories=" << memories << " identitiesMatch=" << identitiesMatch << " eosDrain=0\n";
    return submittedOK == frames.size() && accepted == frames.size()
        && output == frames.size() && delivered == output && identitiesMatch;
}

inline int run(const std::filesystem::path& directory, ID3D11Device* device, bool compareNull) {
    try {
        const auto json = read(config_file(directory), 64 * 1024);
        superconnect::VideoConfig config;
        const auto width = number(config_field(json, "width"));
        const auto height = number(config_field(json, "height"));
        const auto rate = number(config_field(json, "refreshRate"));
        check(width > 0 && width <= 8192 && height > 0 && height <= 8192 && rate > 0 && rate <= 240,
              "video config bounds invalid");
        const auto hdr = config_field(json, "hdr");
        check(config_field(json, "codec") == "\"h264\"" && (hdr == "\"off\"" || hdr == "false"),
              "expected h264 SDR config");
        config.width = static_cast<int>(width); config.height = static_cast<int>(height);
        config.refreshRate = static_cast<int>(rate); config.codec = "h264"; config.hdr = "off";
        const auto lowLatency = config_field(json, "lowLatency");
        check(lowLatency == "true" || lowLatency == "false", "lowLatency must be boolean");
        config.lowLatency = lowLatency == "true";
        const auto frames = load(directory);
        const bool nativeOK = replay("d3d11", device, config, frames);
        const bool nullOK = !compareNull || replay("null-device", nullptr, config, frames);
        if (!nativeOK) diagnose_mft(config, frames.front().bytes);
        std::cout << "REPLAY_D3D11_LIVE_OUTPUT=" << nativeOK << '\n';
        return nativeOK && nullOK ? 0 : 1;
    } catch (const std::exception& error) {
        std::cerr << "REPLAY_ERROR: " << error.what() << '\n';
        return 1;
    }
}
}  // namespace decoder_sample_replay
