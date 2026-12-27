#include "windows_android_lab_support.hpp"
#include "windows_android_wgc_capture.hpp"

#ifdef _WIN32

#include <charconv>
#include <cstdint>
#include <exception>
#include <iostream>
#include <optional>
#include <string>
#include <string_view>
#include <system_error>

namespace {

constexpr int kSkipped = 77;

struct ParsedOptions final {
    bool run = false;
    bool realWgc = false;
    bool testWindow = false;
    bool fullHd = false;
    bool fullRate = false;
    std::optional<std::string> encoder;
    std::optional<std::string> host;
    std::optional<std::string> port;
    std::optional<std::string> presentedSignal;
    std::optional<std::string> monitorIndex;
    std::optional<std::string> soakSeconds;
    std::optional<std::string> stopFile;
    std::string error;
};

bool take_value(
    int& index,
    int argc,
    char** argv,
    std::optional<std::string>& output,
    std::string_view name,
    std::string& error
) {
    if (output) {
        error = "duplicate " + std::string(name);
        return false;
    }
    if (index + 1 >= argc || std::string_view(argv[index + 1]).starts_with("--")) {
        error = "missing value for " + std::string(name);
        return false;
    }
    output = argv[++index];
    return true;
}

ParsedOptions parse(int argc, char** argv) {
    ParsedOptions parsed;
    for (int index = 1; index < argc && parsed.error.empty(); ++index) {
        const std::string_view argument(argv[index]);
        if (argument == "--run") {
            if (parsed.run) parsed.error = "duplicate --run";
            parsed.run = true;
        } else if (argument == "--soak-seconds") {
            take_value(index, argc, argv, parsed.soakSeconds, argument, parsed.error);
        } else if (argument == "--stop-file") {
            take_value(index, argc, argv, parsed.stopFile, argument, parsed.error);
        } else if (argument == "--window-1080p") {
            if (parsed.fullHd) parsed.error = "duplicate --window-1080p";
            parsed.fullHd = true;
        } else if (argument == "--full-rate") {
            if (parsed.fullRate) parsed.error = "duplicate --full-rate";
            parsed.fullRate = true;
        } else if (argument == "--encoder") {
            take_value(index, argc, argv, parsed.encoder, argument, parsed.error);
        } else if (argument == "--test-window") {
            if (parsed.testWindow) parsed.error = "duplicate --test-window";
            parsed.testWindow = true;
        } else if (argument == "--real-wgc") {
            if (parsed.realWgc) parsed.error = "duplicate --real-wgc";
            parsed.realWgc = true;
        } else if (argument == "--host") {
            static_cast<void>(take_value(
                index, argc, argv, parsed.host, argument, parsed.error));
        } else if (argument == "--port") {
            static_cast<void>(take_value(
                index, argc, argv, parsed.port, argument, parsed.error));
        } else if (argument == "--presented-signal") {
            static_cast<void>(take_value(
                index, argc, argv, parsed.presentedSignal, argument, parsed.error));
        } else if (argument == "--monitor-index") {
            static_cast<void>(take_value(
                index, argc, argv, parsed.monitorIndex, argument, parsed.error));
        } else {
            parsed.error = "unknown argument: " + std::string(argument);
        }
    }
    return parsed;
}

bool complete(const ParsedOptions& parsed) {
    return parsed.run && parsed.host && !parsed.host->empty()
        && parsed.port && !parsed.port->empty()
        && (parsed.soakSeconds || (parsed.presentedSignal && !parsed.presentedSignal->empty()))
        && (!parsed.realWgc || (parsed.monitorIndex && !parsed.monitorIndex->empty()));
}

std::optional<std::uint16_t> parse_port(std::string_view value) {
    unsigned int parsed = 0;
    const auto result = std::from_chars(value.data(), value.data() + value.size(), parsed);
    if (result.ec != std::errc{} || result.ptr != value.data() + value.size()
        || parsed == 0 || parsed > 65'535) return std::nullopt;
    return static_cast<std::uint16_t>(parsed);
}

std::optional<std::uint32_t> parse_unsigned(std::string_view value) {
    std::uint32_t parsed = 0;
    const auto result = std::from_chars(value.data(), value.data() + value.size(), parsed);
    if (result.ec != std::errc{} || result.ptr != value.data() + value.size()) {
        return std::nullopt;
    }
    return parsed;
}

}  // namespace

int main(int argc, char** argv) {
    if (argc == 3 && std::string_view(argv[1]) == "--run"
        && (std::string_view(argv[2]) == "--check-window-capture"
            || std::string_view(argv[2]) == "--check-hardware-encoder")) {
        try {
            if (std::string_view(argv[2]) == "--check-hardware-encoder")
                return superconnect::windows_android_lab::check_hardware_encoder();
            return superconnect::windows_android_lab::check_owned_window_capture();
        } catch (const std::exception& error) {
            std::cerr << "FAIL: " << error.what() << '\n';
            return 1;
        }
    }
    const auto parsed = parse(argc, argv);
    if (!parsed.error.empty()) {
        std::cerr << "FAIL: " << parsed.error << '\n';
        return 1;
    }
    if (((parsed.fullHd || parsed.fullRate || parsed.encoder) && !parsed.testWindow)
        || (parsed.encoder && parsed.encoder != "hardware" && parsed.encoder != "software"
            && parsed.encoder != "auto")) {
        std::cerr << "FAIL: window-only flags require --test-window; --encoder auto|hardware|software\n";
        return 1;
    }
    if (parsed.testWindow && (parsed.realWgc || parsed.monitorIndex
            || parsed.host != "127.0.0.1" || !parsed.soakSeconds)) {
        std::cerr << "FAIL: --test-window requires a loopback soak without a monitor\n";
        return 1;
    }
    std::optional<std::uint32_t> duration;
    if (parsed.soakSeconds || parsed.stopFile) {
        if (parsed.soakSeconds) duration = parse_unsigned(*parsed.soakSeconds);
        if (!parsed.run || !parsed.port || !duration || *duration < 15 || *duration > 7200
            || (!parsed.testWindow && !parsed.realWgc)
            || !parsed.stopFile || parsed.stopFile->empty() || parsed.presentedSignal
            || parsed.host != "127.0.0.1" || (!parsed.testWindow && !parsed.monitorIndex)) {
            std::cerr << "FAIL: soak requires --test-window or an explicit monitor, loopback, 15-7200 seconds "
                         "and a fresh --stop-file instead of --presented-signal\n";
            return 1;
        }
    }
    if (!complete(parsed)) {
        std::cout << "SKIP: requires --run --host HOST --port PORT "
                     "--presented-signal PATH; real WGC additionally requires "
                     "--real-wgc --monitor-index INDEX\n";
        return kSkipped;
    }
    if (!parsed.realWgc && parsed.monitorIndex) {
        std::cerr << "FAIL: --monitor-index requires --real-wgc\n";
        return 1;
    }
    const auto port = parse_port(*parsed.port);
    if (!port) {
        std::cerr << "FAIL: invalid --port\n";
        return 1;
    }
    std::optional<std::uint32_t> monitorIndex;
    if (parsed.realWgc) {
        monitorIndex = parse_unsigned(*parsed.monitorIndex);
        if (!monitorIndex) {
            std::cerr << "FAIL: invalid --monitor-index\n";
            return 1;
        }
    }
    try {
        return superconnect::windows_android_lab::run({
            .host = *parsed.host,
            .port = *port,
            .presentedSignal = parsed.presentedSignal.value_or(""),
            .realWgcMonitorIndex = monitorIndex,
            .testWindow = parsed.testWindow,
            .fullHd = parsed.fullHd,
            .fullRate = parsed.fullRate,
            .encoder = parsed.encoder.value_or("auto"),
            .soakSeconds = duration,
            .stopFile = parsed.stopFile.value_or(""),
        });
    } catch (const std::exception& error) {
        std::cerr << "FAIL: " << error.what() << '\n';
        return 1;
    }
}

#else

int main() { return 77; }

#endif
