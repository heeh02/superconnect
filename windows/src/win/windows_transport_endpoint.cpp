#include "win/windows_transport_endpoint.hpp"

#ifdef _WIN32

#include "win/windows_name_lookup.hpp"

#include <algorithm>
#include <condition_variable>
#include <memory>
#include <mutex>
#include <string>
#include <utility>

namespace superconnect {
namespace {

struct NameLookup final : OVERLAPPED {
    NameLookup(std::string_view sourceHost, std::uint16_t port, detail::NameLookupApi provider)
        : OVERLAPPED{}, api(provider), host(sourceHost.begin(), sourceHost.end()),
          service(std::to_wstring(port)) {
        hints.ai_family = AF_UNSPEC;
        hints.ai_socktype = SOCK_STREAM;
        hints.ai_protocol = IPPROTO_TCP;
    }

    // Cancellation can lose a race with completion. Keep only this request alive for the OS
    // callback, including its Winsock lease. No publisher, transport or UI is retained.
    ~NameLookup() {
        if (addresses != nullptr) api.release(addresses);
        if (started) WSACleanup();
    }

    static void CALLBACK completed(DWORD status, DWORD, OVERLAPPED* overlapped) noexcept {
        auto self = std::move(static_cast<NameLookup*>(overlapped)->completionOwner);
        {
            std::scoped_lock lock(self->mutex);
            self->error = status;
            self->ready = true;
        }
        self->changed.notify_all();
    }

    detail::NameLookupApi api;
    std::wstring host;
    std::wstring service;
    ADDRINFOEXW hints{};
    PADDRINFOEXW addresses = nullptr;
    HANDLE handle = nullptr;
    bool started = false;
    std::shared_ptr<NameLookup> completionOwner;
    std::mutex mutex;
    std::condition_variable_any changed;
    DWORD error = ERROR_IO_PENDING;
    bool ready = false;
};

bool numeric_endpoint(const sockaddr* address, ScTransportEndpointV1& output) noexcept {
    if (address == nullptr) return false;
    output = SC_TRANSPORT_ENDPOINT_V1_INIT;
    if (address->sa_family == AF_INET) {
        const auto* ipv4 = reinterpret_cast<const sockaddr_in*>(address);
        output.family = SC_TRANSPORT_FAMILY_IPV4;
        output.port = ntohs(ipv4->sin_port);
        const auto* bytes = reinterpret_cast<const std::uint8_t*>(&ipv4->sin_addr);
        std::copy_n(bytes, 4, output.address);
        return true;
    }
    if (address->sa_family == AF_INET6) {
        const auto* ipv6 = reinterpret_cast<const sockaddr_in6*>(address);
        output.family = SC_TRANSPORT_FAMILY_IPV6;
        output.port = ntohs(ipv6->sin6_port);
        output.scope_id = ipv6->sin6_scope_id;
        std::copy_n(
            reinterpret_cast<const std::uint8_t*>(&ipv6->sin6_addr),
            16,
            output.address
        );
        return true;
    }
    return false;
}

}  // namespace

std::vector<ScTransportEndpointV1> windows_resolve_transport_endpoints(
    std::string_view host,
    std::uint16_t port,
    std::stop_token stop,
    std::chrono::steady_clock::time_point deadline
) {
    return detail::resolve_source_name(host, port, stop, deadline, {});
}

std::vector<ScTransportEndpointV1> detail::resolve_source_name(
    std::string_view host,
    std::uint16_t port,
    std::stop_token stop,
    std::chrono::steady_clock::time_point deadline,
    NameLookupApi api
) {
    using Clock = std::chrono::steady_clock;
    if (host.empty() || port == 0 || stop.stop_requested() || Clock::now() >= deadline) return {};

    // WindowsSourceEndpoint::valid limits the host to printable ASCII. Keep the original
    // AF_UNSPEC stream ordering and let the OS resolve both literals and host names.
    auto lookup = std::make_shared<NameLookup>(host, port, api);
    WSADATA data{};
    if (WSAStartup(MAKEWORD(2, 2), &data) != 0) return {};
    lookup->started = true;
    lookup->completionOwner = lookup;
    const int status = api.begin(
        lookup->host.c_str(), lookup->service.c_str(), NS_ALL, nullptr, &lookup->hints,
        &lookup->addresses, nullptr, lookup.get(), &NameLookup::completed, &lookup->handle);
    if (status != WSA_IO_PENDING) {
        // Synchronous completion has no callback.
        lookup->completionOwner.reset();
        if (status != 0) return {};
    } else {
        std::unique_lock lock(lookup->mutex);
        if (!lookup->changed.wait_until(lock, stop, deadline, [&] { return lookup->ready; })) {
            // Cancel may invoke completed() inline, or find that completion already won.
            // Both cases must discard the result and leave the connector free to return.
            lock.unlock();
            static_cast<void>(api.cancel(&lookup->handle));
            return {};
        }
        if (lookup->error != 0) return {};
    }

    std::vector<ScTransportEndpointV1> result;
    for (auto* current = lookup->addresses; current != nullptr; current = current->ai_next) {
        if (stop.stop_requested() || Clock::now() >= deadline) return {};
        ScTransportEndpointV1 numeric = SC_TRANSPORT_ENDPOINT_V1_INIT;
        if (numeric_endpoint(current->ai_addr, numeric)) result.push_back(numeric);
    }
    return result;
}

ScTransportEndpointV1 windows_transport_listener_endpoint(
    std::uint16_t port,
    bool loopbackOnly
) {
    ScTransportEndpointV1 endpoint = SC_TRANSPORT_ENDPOINT_V1_INIT;
    endpoint.port = port;
    if (loopbackOnly) {
        endpoint.family = SC_TRANSPORT_FAMILY_IPV4;
        endpoint.address[0] = 127;
        endpoint.address[3] = 1;
    } else {
        endpoint.family = SC_TRANSPORT_FAMILY_IPV6;
    }
    return endpoint;
}

}  // namespace superconnect

#endif
