#pragma once

#include <chrono>
#include <cstdint>
#include <optional>
#include <string>
#include <string_view>
#include <vector>

namespace superconnect {

inline constexpr wchar_t windowsDiscoveryType[] = L"_superconnect._tcp.local";

// A DNS-SD observation is only a short-lived address hint. It carries no trust or role.
struct WindowsDiscoveryTicket {
    std::uint64_t generation;
    std::uint64_t revision;
    std::uint32_t interfaceIndex;
    std::wstring instance;
    bool operator==(const WindowsDiscoveryTicket&) const = default;
};

struct WindowsDiscoveryChoice {
    WindowsDiscoveryTicket ticket;
    std::wstring label;
    std::wstring endpoint;
    bool operator==(const WindowsDiscoveryChoice&) const = default;
};

class WindowsDiscoveryCatalog final {
public:
    using Clock = std::chrono::steady_clock;
    using Time = Clock::time_point;
    static constexpr auto duration = std::chrono::seconds(20);
    static constexpr std::size_t maxServices = 32;
    static constexpr std::size_t maxResolutions = 48;

    void begin(std::uint64_t generation, Time now);
    void cancel() noexcept;
    bool active(Time now);
    void observe(std::uint64_t generation, std::uint32_t interfaceIndex,
        std::wstring_view instance, std::uint32_t ttl, Time now);
    void retire_interface(std::uint64_t generation, std::uint32_t interfaceIndex);
    std::optional<WindowsDiscoveryTicket> next(Time now);
    bool contains(const WindowsDiscoveryTicket& ticket, Time now);
    void resolve(const WindowsDiscoveryTicket& ticket, std::wstring_view returnedInstance,
        std::uint32_t returnedInterface, std::uint16_t port,
        const std::vector<std::string>& numericHosts, Time now);
    std::vector<WindowsDiscoveryChoice> choices(Time now);
    std::optional<std::wstring> take(const WindowsDiscoveryChoice& selected, Time now);

private:
    struct Service {
        WindowsDiscoveryTicket ticket;
        Time expires;
        bool requested = false;
        std::vector<std::wstring> endpoints;
    };
    std::vector<Service> services_;
    std::uint64_t generation_ = 0;
    std::uint64_t revision_ = 0;
    std::size_t resolutions_ = 0;
    Time deadline_{};
};

} // namespace superconnect
