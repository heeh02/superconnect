// Explicitly opt in with --owned-service. The service is temporary and carries
// no stable identity. No listener, connection, pairing or capture is started.
#include "win/windows_discovery_browser.hpp"

#include <ws2tcpip.h>
#include <iphlpapi.h>
#include <objbase.h>

#include <algorithm>
#include <atomic>
#include <iostream>
#include <string_view>

using namespace superconnect;
namespace {
std::wstring instanceName, hostName;
WindowsDiscoveryNetwork local;
IP4_ADDRESS address{};
std::uint16_t port{};
ULONG scope{};
std::atomic<DWORD> registered{DNS_REQUEST_PENDING}, removed{DNS_REQUEST_PENDING};
std::atomic_uint announcements{}, resolutions{}, outstanding{}, cancelled{}, unexpected{};
std::atomic_uint ownSrv{}, ownSrvPort{}, ownSrvHost{}, ownA{}, ownIp{}, ownAReversed{},
    regName{}, regHost{}, regPort{}, regV4{}, regInterface{};
std::atomic_uint attempts{}, completions{}, have_instance{}, owned_name{}, has_ipv4{}, own_address{},
    address_other_order{}, have_ipv6{}, has_scope{}, right_scope{}, host_port{}, network_port{};
std::atomic<DWORD> submitStatus{ERROR_NOT_READY}, doneStatus{ERROR_NOT_READY};
std::atomic<PDNS_SERVICE_BROWSE_CALLBACK> browserCallback{};
std::atomic<PDNS_SERVICE_RESOLVE_COMPLETE> resolveCallback{};

bool own(const wchar_t* name, const std::wstring& expected = instanceName) {
    if (!name) return false;
    std::wstring_view text(name);
    if (text.ends_with(L'.')) text.remove_suffix(1);
    return CompareStringOrdinal(text.data(), static_cast<int>(text.size()), expected.data(),
        static_cast<int>(expected.size()), TRUE) == CSTR_EQUAL;
}

void WINAPI registered_service(DWORD status, void*, PDNS_SERVICE_INSTANCE instance) {
    if (status == ERROR_SUCCESS && instance && own(instance->pszInstanceName)) {
        ++regName;
        if (own(instance->pszHostName, hostName)) ++regHost;
        if (instance->wPort == port) ++regPort;
        if (instance->ip4Address && *instance->ip4Address == address) ++regV4;
        if (instance->dwInterfaceIndex == scope || !instance->dwInterfaceIndex) ++regInterface;
    }
    if (instance) DnsServiceFreeInstance(instance);
    registered = status;
}
void WINAPI removed_service(DWORD status, void*, PDNS_SERVICE_INSTANCE instance) {
    if (instance) DnsServiceFreeInstance(instance);
    removed = status;
}

// The test prevents unrelated responses from reaching the application catalog.
// Never print a name, host address, interface name, or TXT field.
void WINAPI only_owned(DWORD status, void* key, PDNS_RECORD records) {
    const auto forward = browserCallback.load();
    if (status != ERROR_SUCCESS) forward(status, key, nullptr);
    else for (auto* record = records; record; record = record->pNext) {
        if (record->wType != DNS_TYPE_PTR && record->wType != DNS_TYPE_SRV
            && record->wType != DNS_TYPE_A) continue;
        const auto encoding = static_cast<DNS_CHARSET>(record->Flags.S.CharSet);
        auto* copy = DnsRecordCopyEx(record, encoding == DnsCharSetUnknown
            ? DnsCharSetUnicode : encoding, DnsCharSetUnicode);
        if (!copy) continue;
        if (copy->wType != DNS_TYPE_PTR) {
            if (copy->wType == DNS_TYPE_SRV && own(copy->pName)) {
                ++ownSrv;
                if (copy->Data.SRV.wPort == port) ++ownSrvPort;
                if (own(copy->Data.SRV.pNameTarget, hostName)) ++ownSrvHost;
            }
            if (copy->wType == DNS_TYPE_A && own(copy->pName, hostName)) {
                ++ownA;
                if (copy->Data.A.IpAddress == address) ++ownIp;
                if (ntohl(copy->Data.A.IpAddress) == address) ++ownAReversed;
            }
            DnsRecordListFree(copy, DnsFreeRecordList);
            continue;
        }
        if (!own(copy->Data.PTR.pNameHost)) {
            DnsRecordListFree(copy, DnsFreeRecordList);
            continue;
        }
        if (copy->dwTtl && !copy->Flags.S.Delete) ++announcements;
        forward(ERROR_SUCCESS, key, copy);
    }
    if (records) DnsRecordListFree(records, DnsFreeRecordList);
    if (status == ERROR_CANCELLED) ++cancelled;
}

DNS_STATUS WINAPI browse(PDNS_SERVICE_BROWSE_REQUEST request, PDNS_SERVICE_CANCEL cancel) {
    if (request->InterfaceIndex != scope || !scope) return ERROR_INVALID_PARAMETER;
    browserCallback = request->pBrowseCallback;
    request->pBrowseCallback = only_owned;
    return DnsServiceBrowse(request, cancel);
}

void WINAPI resolved(DWORD status, void* key, PDNS_SERVICE_INSTANCE instance) {
    doneStatus = status;
    ++completions;
    if (status == ERROR_SUCCESS && instance) {
        ++have_instance;
        if (own(instance->pszInstanceName)) {
            ++owned_name;
            if (instance->ip4Address) {
                ++has_ipv4;
                if (*instance->ip4Address == address) ++own_address;
                if (htonl(*instance->ip4Address) == address) ++address_other_order;
            }
            if (instance->ip6Address) ++have_ipv6;
            if (instance->dwInterfaceIndex) ++has_scope;
            if (!instance->dwInterfaceIndex || instance->dwInterfaceIndex == scope) ++right_scope;
            if (instance->wPort == port) ++host_port;
            if (ntohs(instance->wPort) == port) ++network_port;
        }
    }
    if (status == ERROR_SUCCESS && instance && own(instance->pszInstanceName)
        && instance->ip4Address && *instance->ip4Address == address && instance->wPort == port
        && (!instance->dwInterfaceIndex || instance->dwInterfaceIndex == scope)) ++resolutions;
    resolveCallback.load()(status, key, instance);
    --outstanding;
}

DNS_STATUS WINAPI resolve(PDNS_SERVICE_RESOLVE_REQUEST request, PDNS_SERVICE_CANCEL cancel) {
    if (!own(request->QueryName) || request->InterfaceIndex != scope) {
        ++unexpected;
        return ERROR_INVALID_PARAMETER;
    }
    resolveCallback = request->pResolveCompletionCallback;
    request->pResolveCompletionCallback = resolved;
    ++outstanding;
    ++attempts;
    const auto result = DnsServiceResolve(request, cancel);
    submitStatus = result;
    if (result != DNS_REQUEST_PENDING) --outstanding;
    return result;
}

template<class Condition> bool wait_for(Condition done, DWORD limit = 6000) {
    const auto until = GetTickCount64() + limit;
    while (!done() && GetTickCount64() < until) Sleep(25);
    return done();
}

struct Reservation {
    SOCKET socket = INVALID_SOCKET;
    ~Reservation() { if (socket != INVALID_SOCKET) closesocket(socket); }

    bool prepare() {
        GUID id{};
        wchar_t guid[40]{};
        if (FAILED(CoCreateGuid(&id)) || StringFromGUID2(id, guid, 40) != 39) return false;
        instanceName = L"Superconnect-QA-" + std::wstring(guid + 1, 36) + L"._superconnect._tcp.local";
        local = WindowsDiscoveryNetwork::inspect();
        MIB_UNICASTIPADDRESS_TABLE* table = nullptr;
        if (GetUnicastIpAddressTable(AF_INET, &table) != NO_ERROR) return false;
        sockaddr_in endpoint{};
        for (ULONG i = 0; i < table->NumEntries; ++i) {
            const auto& row = table->Table[i];
            const auto first = row.Address.Ipv4.sin_addr.S_un.S_un_b.s_b1;
            if (row.DadState != IpDadStatePreferred || row.SkipAsSource || !first
                || first == 127 || first >= 224 || std::find(local.indices.begin(),
                    local.indices.end(), row.InterfaceIndex) == local.indices.end()) continue;
            endpoint = row.Address.Ipv4;
            scope = row.InterfaceIndex;
            address = endpoint.sin_addr.S_un.S_addr;
            break;
        }
        FreeMibTable(table);
        if (!scope) return false;
        local.indices = {scope};
        // Reserve a currently unused high port so the short-lived announcement
        // can never direct a connection to a different service. Never listen.
        socket = ::socket(AF_INET, SOCK_STREAM, IPPROTO_TCP);
        const BOOL exclusive = TRUE;
        int size = sizeof(endpoint);
        endpoint.sin_port = 0;
        if (socket == INVALID_SOCKET || setsockopt(socket, SOL_SOCKET, SO_EXCLUSIVEADDRUSE,
                reinterpret_cast<const char*>(&exclusive), sizeof(exclusive)) != 0
            || bind(socket, reinterpret_cast<sockaddr*>(&endpoint), sizeof(endpoint)) != 0
            || getsockname(socket, reinterpret_cast<sockaddr*>(&endpoint), &size) != 0) return false;
        port = ntohs(endpoint.sin_port);
        return port && port != 8888;
    }
};

int run() {
    Reservation reservation;
    if (!reservation.prepare()) { std::cerr << "isolated interface unavailable\n"; return 1; }
    const auto host = instanceName.substr(0, instanceName.find(L'.')) + L".local";
    hostName = host;
    auto* instance = DnsServiceConstructInstance(instanceName.c_str(), host.c_str(),
        &address, nullptr, port, 0, 0, 0, nullptr, nullptr);
    if (!instance) return 1;
    DNS_SERVICE_REGISTER_REQUEST request{};
    request.Version = DNS_QUERY_REQUEST_VERSION1;
    request.InterfaceIndex = scope;
    request.pServiceInstance = instance;
    request.pRegisterCompletionCallback = registered_service;
    DNS_SERVICE_CANCEL operation{};
    WindowsDiscoveryApi api;
    api.inspect = [] { return local; };
    api.browse = browse;
    api.resolve = resolve;
    WindowsDiscoveryBrowser session(api);
    const auto start = session.start();
    const auto submission = start ? DnsServiceRegister(&request, &operation) : ERROR_NOT_READY;
    if (submission == DNS_REQUEST_PENDING) {
        if (!wait_for([] { return registered != DNS_REQUEST_PENDING; })) {
            static_cast<void>(DnsServiceRegisterCancel(&operation));
            if (!wait_for([] { return registered != DNS_REQUEST_PENDING; })) {
                std::cerr << "registration callback timeout" << std::endl;
                std::_Exit(1); // WinDNS ties registration to this opt-in process.
            }
        }
    } else registered = submission;
    unsigned rows = 0;
    bool observed = false;
    if (registered == ERROR_SUCCESS) {
        observed = wait_for([&] {
            rows += static_cast<unsigned>(session.poll().size());
            return resolutions.load() && !outstanding.load();
        }, 16500);
        rows += static_cast<unsigned>(session.poll().size());
        request.pRegisterCompletionCallback = removed_service;
        DNS_SERVICE_CANCEL retirement{};
        const auto removal = DnsServiceDeRegister(&request, &retirement);
        if (removal != DNS_REQUEST_PENDING) removed = removal;
        if (!wait_for([] { return removed != DNS_REQUEST_PENDING; })) {
            std::cerr << "deregistration callback timeout" << std::endl;
            std::_Exit(1);
        }
    }
    session.cancel();
    const bool drained = !start || wait_for([] { return cancelled.load() && !outstanding.load(); });
    DnsServiceFreeInstance(instance);
    std::cout << "registrationStatus=" << registered.load() << " deregistrationStatus=" << removed.load()
              << " ownedAnnouncements=" << announcements.load() << " ownedPortMatches=" << resolutions.load()
              << " localRows=" << rows << " cancelled=" << cancelled.load()
              << " remaining=" << outstanding.load() << " unexpectedQueries=" << unexpected.load()
              << " listenerStarted=0" << std::endl;
    std::cout << "attempts=" << attempts.load() << " completions=" << completions.load()
              << " submitStatus=" << submitStatus.load() << " doneStatus=" << doneStatus.load()
              << " instance=" << have_instance.load() << " exactName=" << owned_name.load()
              << " hasIpv4=" << has_ipv4.load() << " addressMatch=" << own_address.load()
              << " addressReversed=" << address_other_order.load() << " hasIpv6=" << have_ipv6.load()
              << " scopePresent=" << has_scope.load() << " scopeMatch=" << right_scope.load() << " hostPort=" << host_port.load()
              << " networkPort=" << network_port.load() << std::endl;
    std::cout << "regName=" << regName.load() << " regHost=" << regHost.load()
              << " regPort=" << regPort.load() << " regIPv4=" << regV4.load()
              << " regInterface=" << regInterface.load() << " ownedSrv=" << ownSrv.load()
              << " ownSrvPort=" << ownSrvPort.load() << " ownSrvHost=" << ownSrvHost.load()
              << " ownA=" << ownA.load() << " ownIp=" << ownIp.load()
              << " ownAReversed=" << ownAReversed.load() << std::endl;
    if (!drained) std::_Exit(1);
    return start && registered == ERROR_SUCCESS && removed == ERROR_SUCCESS && observed
        && announcements.load() && !rows && !unexpected.load() ? 0 : 1;
}
} // namespace

int main(int argc, char** argv) {
    if (argc != 2 || std::string_view(argv[1]) != "--owned-service") {
        std::cout << "SKIP: temporary local DNS-SD registration requires explicit opt-in\n";
        return 77;
    }
    WSADATA winsock{};
    if (WSAStartup(MAKEWORD(2, 2), &winsock) != 0) return 1;
    const auto result = run();
    WSACleanup();
    return result;
}
