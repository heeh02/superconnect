#include "win/windows_discovery_catalog.hpp"
#include "win/windows_source_endpoint_text.hpp"

#include <algorithm>

namespace superconnect {
namespace {
constexpr std::wstring_view suffix = L"._superconnect._tcp.local";

bool equal_name(std::wstring_view a, std::wstring_view b) {
    const auto lower = [](wchar_t c) { return c >= L'A' && c <= L'Z' ? c + 32 : c; };
    return a.size() == b.size() && std::equal(a.begin(), a.end(), b.begin(),
        [lower](wchar_t x, wchar_t y) { return lower(x) == lower(y); });
}

std::wstring_view normalized(std::wstring_view name) {
    if (name.ends_with(L'.')) name.remove_suffix(1);
    return name;
}

bool valid_instance(std::wstring_view instance) {
    if (instance.size() <= suffix.size() || instance.size() > 63 + suffix.size()
        || !equal_name(instance.substr(instance.size() - suffix.size()), suffix)) return false;
    const auto label = instance.substr(0, instance.size() - suffix.size());
    if (label.front() == L' ' || label.back() == L' ') return false;
    return std::none_of(label.begin(), label.end(), [](wchar_t c) {
        // Keep service text on one line, without bidi overrides of the rendered address.
        return c < 0x20 || (c >= 0x7f && c <= 0x9f) || c == 0x061c
            || (c >= 0x200b && c <= 0x200f) || (c >= 0x2028 && c <= 0x202e)
            || (c >= 0x2066 && c <= 0x2069);
    });
}

} // namespace

void WindowsDiscoveryCatalog::begin(std::uint64_t generation, Time now) {
    cancel();
    generation_ = generation;
    deadline_ = now + duration;
    resolutions_ = 0;
}

void WindowsDiscoveryCatalog::cancel() noexcept {
    generation_ = 0;
    services_.clear();
}

bool WindowsDiscoveryCatalog::active(Time now) {
    if (!generation_ || now >= deadline_) { cancel(); return false; }
    std::erase_if(services_, [now](const Service& service) { return now >= service.expires; });
    return true;
}

void WindowsDiscoveryCatalog::observe(std::uint64_t generation, std::uint32_t interfaceIndex,
    std::wstring_view instance, std::uint32_t ttl, Time now) {
    instance = normalized(instance);
    if (!active(now) || generation != generation_ || !interfaceIndex || !valid_instance(instance)) return;
    const auto found = std::find_if(services_.begin(), services_.end(), [&](const Service& service) {
        return service.ticket.interfaceIndex == interfaceIndex
            && equal_name(service.ticket.instance, instance);
    });
    const auto expires = std::min(deadline_, now + std::chrono::seconds(ttl));
    if (found != services_.end()) {
        // A repeated PTR renews the lease, including while resolution or selection
        // is in progress. A goodbye, expiry or interface loss retires the ticket.
        if (ttl) found->expires = expires;
        else services_.erase(found);
        return;
    }
    if (!ttl || services_.size() >= maxServices) return;
    services_.push_back({{generation, ++revision_, interfaceIndex, std::wstring(instance)},
                         expires, false, {}});
}

void WindowsDiscoveryCatalog::retire_interface(
    std::uint64_t generation, std::uint32_t interfaceIndex) {
    if (generation != generation_) return;
    std::erase_if(services_, [interfaceIndex](const Service& item) {
        return item.ticket.interfaceIndex == interfaceIndex;
    });
}

std::optional<WindowsDiscoveryTicket> WindowsDiscoveryCatalog::next(Time now) {
    if (!active(now) || resolutions_ >= maxResolutions) return std::nullopt;
    for (auto& service : services_) {
        if (service.requested) continue;
        service.requested = true;
        ++resolutions_;
        return service.ticket;
    }
    return std::nullopt;
}

bool WindowsDiscoveryCatalog::contains(const WindowsDiscoveryTicket& ticket, Time now) {
    return active(now) && std::any_of(services_.begin(), services_.end(),
        [&](const Service& item) { return item.ticket == ticket; });
}

void WindowsDiscoveryCatalog::resolve(const WindowsDiscoveryTicket& ticket,
    std::wstring_view returnedInstance, std::uint32_t returnedInterface, std::uint16_t port,
    const std::vector<std::string>& numericHosts, Time now) {
    if (!active(now) || !port || (returnedInterface && returnedInterface != ticket.interfaceIndex)
        || !equal_name(ticket.instance, normalized(returnedInstance))) return;
    for (auto& service : services_) {
        if (service.ticket != ticket || !service.requested) continue;
        for (const auto& host : numericHosts) {
            if (service.endpoints.size() == 2) break;
            const bool ipv6 = host.find(':') != std::string::npos;
            if (host.empty() || (!ipv6 && host.find_first_not_of("0123456789.") != std::string::npos))
                continue;
            const auto text = (ipv6 ? "[" + host + "]" : host)
                + ":" + std::to_string(port);
            const auto parsed = parse_windows_source_endpoint_text(text, 8888);
            if (!parsed || parsed->host != host || parsed->port != port) continue;
            const std::wstring endpoint(text.begin(), text.end());
            if (std::find(service.endpoints.begin(), service.endpoints.end(), endpoint)
                == service.endpoints.end()) service.endpoints.push_back(endpoint);
        }
        return;
    }
}

std::vector<WindowsDiscoveryChoice> WindowsDiscoveryCatalog::choices(Time now) {
    std::vector<WindowsDiscoveryChoice> result;
    if (!active(now)) return result;
    for (const auto& service : services_) {
        const auto& ticket = service.ticket;
        for (const auto& endpoint : service.endpoints)
            result.push_back({ticket, ticket.instance.substr(0, ticket.instance.size() - suffix.size()),
                              endpoint});
    }
    return result;
}

std::optional<std::wstring> WindowsDiscoveryCatalog::take(
    const WindowsDiscoveryChoice& selected, Time now) {
    const auto current = choices(now);
    if (std::find(current.begin(), current.end(), selected) == current.end()) return std::nullopt;
    cancel();
    return selected.endpoint;
}

} // namespace superconnect
