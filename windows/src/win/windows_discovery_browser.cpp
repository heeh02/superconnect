#include "win/windows_discovery_browser.hpp"

#ifdef _WIN32
#include <algorithm>
#include <atomic>
#include <limits>
#include <mutex>
#include <unordered_map>

namespace superconnect {
namespace {
using Clock = WindowsDiscoveryCatalog::Clock;

struct ReturnedRecords {
    PDNS_RECORD records;
    ~ReturnedRecords() { if (records) DnsRecordListFree(records, DnsFreeRecordList); }
};

struct ReturnedInstance {
    PDNS_SERVICE_INSTANCE instance;
    ~ReturnedInstance() { if (instance) DnsServiceFreeInstance(instance); }
};
} // namespace

struct WindowsDiscoveryBrowser::State final {
    struct Request {
        std::weak_ptr<State> owner;
        std::uint64_t generation = 0;
        std::uint32_t index = 0;
        std::optional<WindowsDiscoveryTicket> ticket;
        DNS_SERVICE_BROWSE_REQUEST browse{};
        DNS_SERVICE_RESOLVE_REQUEST resolve{};
        DNS_SERVICE_CANCEL cancellation{};
        std::atomic_bool failed = false;
        std::atomic_bool complete = false;
    };
    using Call = std::shared_ptr<Request>;

    // WinDNS can complete while cancellation is in progress. An opaque,
    // never-reused context keeps late callbacks from dereferencing a stale
    // application object. Own the request buffers until terminal delivery.
    struct Calls {
        std::mutex mutex;
        std::uintptr_t next = 0;
        std::unordered_map<void*, Call> live;

        void* track(const Call& call) {
            std::scoped_lock lock(mutex);
            if (live.size() >= 96 || next == std::numeric_limits<std::uintptr_t>::max()) return nullptr;
            auto* key = reinterpret_cast<void*>(++next);
            live.emplace(key, call);
            return key;
        }

        Call find(void* key, bool terminal) {
            std::scoped_lock lock(mutex);
            const auto found = live.find(key);
            if (found == live.end()) return {};
            auto call = found->second;
            if (terminal) {
                call->complete = true;
                live.erase(found);
            }
            return call;
        }
    };

    static Calls& calls() {
        // The callback entry point must outlive the process's last window,
        // including when OS cancellation overlaps static destruction.
        static auto* registry = new Calls;
        return *registry;
    }

    static void WINAPI on_browse(DWORD status, void* context, PDNS_RECORD records) noexcept {
        ReturnedRecords release{records};
        try {
            const auto call = calls().find(context, status == ERROR_CANCELLED);
            if (!call) return;
            const auto owner = call->owner.lock();
            if (!owner) return;
            std::scoped_lock lock(owner->mutex);
            if (status != ERROR_SUCCESS) {
                call->failed = true;
                owner->catalog.retire_interface(call->generation, call->index);
                return;
            }
            if (call->complete || call->failed) return;
            const auto now = Clock::now();
            for (auto* item = records; item; item = item->pNext) {
                if (item->wType != DNS_TYPE_PTR || !item->Data.PTR.pNameHost) continue;
                ReturnedRecords converted{nullptr};
                auto* record = item;
                const auto encoding = static_cast<DNS_CHARSET>(item->Flags.S.CharSet);
                if (encoding != DnsCharSetUnicode && encoding != DnsCharSetUnknown) {
                    converted.records = DnsRecordCopyEx(item, encoding, DnsCharSetUnicode);
                    record = converted.records;
                }
                if (!record || !record->Data.PTR.pNameHost) continue;
                owner->catalog.observe(call->generation, call->index, record->Data.PTR.pNameHost,
                    item->Flags.S.Delete ? 0 : item->dwTtl, now);
            }
        } catch (...) {
            // An unavailable hint cannot become a connection.
        }
    }

    static void WINAPI on_resolve(DWORD status, void* context, PDNS_SERVICE_INSTANCE instance) noexcept {
        ReturnedInstance release{instance};
        try {
            const auto call = calls().find(context, true);
            if (!call || !call->ticket || status != ERROR_SUCCESS || !instance
                || !instance->pszInstanceName) return;
            const auto owner = call->owner.lock();
            if (!owner) return;
            const auto hosts = owner->network.remote_addresses(*instance);
            std::scoped_lock lock(owner->mutex);
            owner->catalog.resolve(*call->ticket, instance->pszInstanceName,
                instance->dwInterfaceIndex, instance->wPort, hosts, Clock::now());
        } catch (...) {
            // Always return WinDNS-owned memory, including on allocation failure.
        }
    }

    static bool submit(const Call& call, const WindowsDiscoveryApi& api) {
        auto* context = calls().track(call);
        if (!context) return false;
        DNS_STATUS result;
        if (call->ticket) {
            auto& request = call->resolve;
            request.Version = DNS_QUERY_REQUEST_VERSION1;
            request.InterfaceIndex = call->index;
            request.QueryName = call->ticket->instance.data();
            request.pResolveCompletionCallback = on_resolve;
            request.pQueryContext = context;
            result = api.resolve(&request, &call->cancellation);
        } else {
            auto& request = call->browse;
            request.Version = DNS_QUERY_REQUEST_VERSION1;
            request.InterfaceIndex = call->index;
            request.QueryName = windowsDiscoveryType;
            request.pBrowseCallback = on_browse;
            request.pQueryContext = context;
            result = api.browse(&request, &call->cancellation);
        }
        if (result == DNS_REQUEST_PENDING) return true;
        calls().find(context, true);
        return false;
    }

    static void stop(const Call& call, const WindowsDiscoveryApi& api) noexcept {
        if (call->complete) return;
        // Do not hold either mutex across an API that can deliver a callback.
        if (call->ticket) static_cast<void>(api.cancelResolve(&call->cancellation));
        else static_cast<void>(api.cancelBrowse(&call->cancellation));
    }

    std::mutex mutex;
    WindowsDiscoveryCatalog catalog;
    WindowsDiscoveryNetwork network;
    std::vector<Call> browsing;
    std::vector<Call> resolving;
};

WindowsDiscoveryBrowser::WindowsDiscoveryBrowser(WindowsDiscoveryApi api) noexcept : api_(api) {}
WindowsDiscoveryBrowser::~WindowsDiscoveryBrowser() { cancel(); }

bool WindowsDiscoveryBrowser::start() {
    cancel();
    auto state = std::make_shared<State>();
    state->network = api_.inspect();
    if (state->network.indices.empty()) return false;
    state->catalog.begin(++generation_, Clock::now());
    state_ = state;
    for (const auto index : state->network.indices) {
        if (!index || state->browsing.size() == 8) continue;
        auto call = std::make_shared<State::Request>();
        call->owner = state;
        call->generation = generation_;
        call->index = index;
        state->browsing.push_back(call);
        if (!State::submit(call, api_)) state->browsing.pop_back();
    }
    if (state->browsing.empty()) cancel();
    return active();
}

std::vector<WindowsDiscoveryChoice> WindowsDiscoveryBrowser::poll() {
    auto state = state_;
    if (!state) return {};
    bool expired;
    {
        std::scoped_lock lock(state->mutex);
        expired = !state->catalog.active(Clock::now());
    }
    std::erase_if(state->browsing, [&](const State::Call& call) {
        if (!call->failed && !call->complete) return false;
        State::stop(call, api_);
        return true;
    });
    if (expired || state->browsing.empty()) { cancel(); return {}; }
    std::erase_if(state->resolving, [&](const State::Call& call) {
        if (call->complete) return true;
        {
            std::scoped_lock lock(state->mutex);
            if (state->catalog.contains(*call->ticket, Clock::now())) return false;
        }
        State::stop(call, api_);
        return true;
    });
    while (state->resolving.size() < 4) {
        std::optional<WindowsDiscoveryTicket> ticket;
        {
            std::scoped_lock lock(state->mutex);
            ticket = state->catalog.next(Clock::now());
        }
        if (!ticket) break;
        auto call = std::make_shared<State::Request>();
        call->owner = state;
        call->index = ticket->interfaceIndex;
        call->ticket = std::move(ticket);
        state->resolving.push_back(call);
        if (!State::submit(call, api_)) state->resolving.pop_back();
    }
    std::scoped_lock lock(state->mutex);
    return state->catalog.choices(Clock::now());
}

std::optional<std::wstring> WindowsDiscoveryBrowser::take(const WindowsDiscoveryChoice& choice) {
    const auto state = state_;
    if (!state) return std::nullopt;
    std::optional<std::wstring> value;
    {
        std::scoped_lock lock(state->mutex);
        value = state->catalog.take(choice, Clock::now());
    }
    if (value) cancel();
    return value;
}

void WindowsDiscoveryBrowser::cancel() noexcept {
    auto state = std::move(state_);
    if (!state) return;
    {
        std::scoped_lock lock(state->mutex);
        state->catalog.cancel();
    }
    for (const auto& call : state->browsing) State::stop(call, api_);
    for (const auto& call : state->resolving) State::stop(call, api_);
}

} // namespace superconnect
#endif
