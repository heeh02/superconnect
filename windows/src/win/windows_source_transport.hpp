#pragma once

#ifdef _WIN32

#include <cstdint>
#include <functional>
#include <memory>
#include <string>
#include <vector>

namespace superconnect {

struct WindowsSourceEndpoint final {
    std::string host;
    std::uint16_t port = 0;

    [[nodiscard]] bool valid() const noexcept;
};

struct WindowsSourceTransportIdentity final {
    std::uint64_t generation = 0;
    std::uint64_t attempt = 0;
    std::uint64_t operation = 0;

    friend bool operator==(
        const WindowsSourceTransportIdentity&,
        const WindowsSourceTransportIdentity&)
        = default;
};

struct WindowsSourceTransportCallbacks final {
    std::function<void(WindowsSourceTransportIdentity)> onConnected;
    std::function<void(
        WindowsSourceTransportIdentity,
        std::vector<std::uint8_t>)> onBytes;
    std::function<void(
        WindowsSourceTransportIdentity,
        std::uint64_t writeOperation,
        bool)> onWriteCompleted;
    std::function<void(WindowsSourceTransportIdentity)> onClosed;
};

/// Client adapter over the shared Rust TCP transport. Rust owns the bounded asynchronous writer;
/// completion callbacks carry the connection identity and a completed local socket write.
class WindowsSourceTransport final {
public:
    WindowsSourceTransport();
    ~WindowsSourceTransport();

    WindowsSourceTransport(const WindowsSourceTransport&) = delete;
    WindowsSourceTransport& operator=(const WindowsSourceTransport&) = delete;

    [[nodiscard]] bool start(
        const WindowsSourceEndpoint& endpoint,
        WindowsSourceTransportIdentity identity,
        WindowsSourceTransportCallbacks callbacks
    );
    [[nodiscard]] bool enqueue(
        WindowsSourceTransportIdentity identity,
        std::uint64_t writeOperation,
        std::vector<std::uint8_t> bytes
    );
    void stop_and_drain() noexcept;
    [[nodiscard]] bool running() const noexcept;
    [[nodiscard]] bool connected() const noexcept;

private:
    struct Impl;
    std::unique_ptr<Impl> impl_;
};

}  // namespace superconnect

#endif
