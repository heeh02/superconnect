#include "win/windows_name_lookup.hpp"

#ifdef _WIN32

#include <atomic>
#include <chrono>
#include <iostream>
#include <semaphore>
#include <stdexcept>
#include <string_view>
#include <thread>

namespace {

using namespace std::chrono_literals;
using Clock = std::chrono::steady_clock;
using superconnect::detail::NameLookupApi;
using superconnect::detail::resolve_source_name;
using superconnect::windows_resolve_transport_endpoints;

void require(bool value, const char* message) {
    if (!value) throw std::runtime_error(message);
}

enum class Mode { immediate, failed, earlyCallback, pending, cancelled, timeout, lateCallback };

// Serialized fixture. The provider retains the caller's actual result pointer and OVERLAPPED,
// as the OS does, so a late completion exercises the request's real storage lifetime.
struct Probe final {
    explicit Probe(Mode mode) : behavior(mode) {
        current = this;
        ipv4.sin_family = AF_INET;
        ipv4.sin_port = htons(3531);
        ipv4.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
        address.ai_family = AF_INET;
        address.ai_addrlen = sizeof(ipv4);
        address.ai_addr = reinterpret_cast<sockaddr*>(&ipv4);
    }
    ~Probe() { current = nullptr; }

    static int WSAAPI begin(
        PCWSTR host, PCWSTR service, DWORD space, LPGUID provider, const ADDRINFOEXW* hints,
        PADDRINFOEXW* output, timeval*, LPOVERLAPPED overlap,
        LPLOOKUPSERVICE_COMPLETION_ROUTINE notify, LPHANDLE token
    ) {
        auto& self = *current;
        ++self.begins;
        if (space != NS_ALL || provider || !hints || hints->ai_family != AF_UNSPEC ||
            hints->ai_protocol != IPPROTO_TCP || hints->ai_socktype != SOCK_STREAM ||
            !output || !overlap || overlap->hEvent || !notify || !token ||
            std::wstring_view(host) != L"lookup.example" || std::wstring_view(service) != L"3531") {
            self.valid = false;
            return WSAEINVAL;
        }
        self.hostStorage = host;
        self.result = output;
        self.overlapped = overlap;
        self.complete = notify;
        *token = &self;
        switch (self.behavior) {
        case Mode::immediate: *output = &self.address; return 0;
        case Mode::failed: return WSAHOST_NOT_FOUND;
        case Mode::earlyCallback: self.finish(0); break;
        default: self.pending.release(); break;
        }
        return WSA_IO_PENDING;
    }

    static int WSAAPI cancel(LPHANDLE token) {
        auto& self = *current;
        ++self.cancels;
        if (!token || *token != &self) self.valid = false;
        if (self.behavior == Mode::lateCallback) return WSA_INVALID_HANDLE;
        // GetAddrInfoExCancel may signal completion on the cancelling thread.
        self.finish(WSA_E_CANCELLED);
        return 0;
    }

    static void WSAAPI release(PADDRINFOEXW value) {
        if (value != &current->address) current->valid = false;
        ++current->releases;
    }

    void finish(DWORD status) {
        if (std::wstring_view(hostStorage) != L"lookup.example") valid = false;
        if (status == 0) *result = &address;
        ++callbacks;
        complete(status, 0, overlapped);
    }

    static inline Probe* current = nullptr;
    const Mode behavior;
    const NameLookupApi api{&begin, &cancel, &release};
    sockaddr_in ipv4{};
    ADDRINFOEXW address{};
    PCWSTR hostStorage = nullptr;
    PADDRINFOEXW* result = nullptr;
    LPOVERLAPPED overlapped = nullptr;
    LPLOOKUPSERVICE_COMPLETION_ROUTINE complete = nullptr;
    std::binary_semaphore pending{0};
    std::atomic<bool> valid = true;
    std::atomic<unsigned> begins = 0, cancels = 0, callbacks = 0, releases = 0;
};

bool loopback(const ScTransportEndpointV1& endpoint, std::uint16_t port) {
    return endpoint.family == SC_TRANSPORT_FAMILY_IPV4 && endpoint.port == port &&
        endpoint.address[0] == 127 && endpoint.address[1] == 0 &&
        endpoint.address[2] == 0 && endpoint.address[3] == 1;
}

void test_native_literals() {
    const auto deadline = Clock::now() + 5s;
    const auto ipv4 = windows_resolve_transport_endpoints("127.0.0.1", 8888, {}, deadline);
    require(!ipv4.empty() && loopback(ipv4.front(), 8888), "IPv4 resolution changed");
    const auto ipv6 = windows_resolve_transport_endpoints("::1", 4444, {}, deadline);
    require(!ipv6.empty() && ipv6.front().family == SC_TRANSPORT_FAMILY_IPV6 &&
        ipv6.front().port == 4444 && ipv6.front().address[15] == 1, "IPv6 resolution changed");
    // Parse a literal only. No socket is opened on any interface.
    const auto scoped = windows_resolve_transport_endpoints("fe80::1%7", 7777, {}, deadline);
    require(!scoped.empty() && scoped.front().scope_id == 7 && scoped.front().port == 7777,
            "scoped IPv6 lost its interface or port");
}

void test_synchronous_lookup(Mode mode) {
    Probe probe(mode);
    std::stop_source cancelled;
    cancelled.request_stop();
    const auto later = Clock::now() + 2s;
    require(resolve_source_name("lookup.example", 3531, cancelled.get_token(), later, probe.api).empty() &&
        resolve_source_name("lookup.example", 3531, {}, Clock::now(), probe.api).empty() &&
        probe.begins == 0, "a cancelled or expired operation started a lookup");
    const auto result = resolve_source_name("lookup.example", 3531, {}, later, probe.api);
    require(probe.valid && probe.begins == 1 && probe.cancels == 0, "invalid lookup request");
    require(probe.callbacks == (mode == Mode::earlyCallback ? 1u : 0u), "unexpected callbacks");
    if (mode == Mode::failed) {
        require(result.empty() && probe.releases == 0, "failed call returned an endpoint");
    } else {
        require(result.size() == 1 && loopback(result.front(), 3531) && probe.releases == 1,
                "synchronous result was lost or released incorrectly");
    }
}

void test_pending_lookup(Mode mode) {
    Probe probe(mode);
    std::vector<ScTransportEndpointV1> result;
    std::jthread connector([&](std::stop_token stop) {
        const auto deadline = Clock::now() + (mode == Mode::timeout ? 50ms : 10s);
        result = resolve_source_name("lookup.example", 3531, stop, deadline, probe.api);
    });
    require(probe.pending.try_acquire_for(2s), "connector never issued a lookup");
    const auto started = Clock::now();
    if (mode == Mode::pending) probe.finish(0);
    if (mode == Mode::cancelled || mode == Mode::lateCallback) connector.request_stop();
    connector.join();
    require(Clock::now() - started < 1500ms, "pending DNS prevented connector shutdown");
    require(probe.begins == 1 && probe.valid, "incorrect async provider arguments");
    if (mode == Mode::pending) {
        require(result.size() == 1 && loopback(result.front(), 3531) &&
            probe.cancels == 0 && probe.releases == 1, "asynchronous resolution did not complete");
    } else {
        require(result.empty() && probe.cancels == 1 && probe.releases == 0,
                "cancelled lookup published an endpoint or leaked a result");
        if (mode == Mode::lateCallback) {
            require(probe.callbacks == 0, "provider race did not delay completion");
            probe.finish(0);
            require(probe.valid && result.empty() && probe.releases == 1,
                    "late provider result outlived its storage or was published after shutdown");
        }
    }
    require(probe.callbacks == 1, "pending lookup did not settle exactly once");
}

}  // namespace

void run_windows_name_lookup_tests() {
    test_native_literals();
    for (const auto mode : {Mode::immediate, Mode::failed, Mode::earlyCallback}) {
        test_synchronous_lookup(mode);
    }
    for (const auto mode : {Mode::pending, Mode::cancelled, Mode::timeout, Mode::lateCallback}) {
        test_pending_lookup(mode);
    }
    std::cout << "ok: Winsock IPv4, IPv6, scope, async success, Stop, timeout and late delivery PASS\n";
}

#endif
