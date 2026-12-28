#include "win/windows_discovery_window.hpp"
#include "win/windows_source_view.hpp"
#include <ws2tcpip.h>

#include <cstdlib>
#include <iostream>
#include <thread>

using namespace superconnect;
namespace {
void require(bool value, const char* message) {
    if (!value) { std::cerr << "FAILED " << message << '\n'; std::exit(1); }
}

constexpr wchar_t service[] = L"Fixture._superconnect._tcp.local";

struct Browse {
    PDNS_SERVICE_BROWSE_CALLBACK callback{};
    void* context{};
    PDNS_SERVICE_CANCEL cancellation{};

    void announce(DWORD ttl = 120, bool removed = false) const {
        DNS_RECORD record{};
        wchar_t type[] = L"_superconnect._tcp.local";
        std::wstring name(service);
        record.pName = type;
        record.wType = DNS_TYPE_PTR;
        record.wDataLength = static_cast<WORD>(sizeof(record.Data.PTR));
        record.Flags.S.CharSet = DnsCharSetUnicode;
        record.Flags.S.Delete = removed;
        record.dwTtl = ttl;
        record.Data.PTR.pNameHost = name.data();
        auto* copy = DnsRecordCopyEx(&record, DnsCharSetUnicode, DnsCharSetUnicode);
        require(copy != nullptr, "create an owned WinDNS record");
        callback(ERROR_SUCCESS, context, copy);
    }
};

struct Resolve {
    PDNS_SERVICE_RESOLVE_COMPLETE callback{};
    void* context{};
    PDNS_SERVICE_CANCEL cancellation{};

    void answer(const char* host = "192.0.2.5", std::uint16_t port = 8894) const {
        IP4_ADDRESS v4{};
        require(InetPtonA(AF_INET, host, &v4) == 1, "numeric test address");
        auto* value = DnsServiceConstructInstance(
            service, L"fixture.local", &v4, nullptr, port, 0, 0, 0, nullptr, nullptr);
        require(value != nullptr, "construct a service with no TXT");
        value->dwInterfaceIndex = 7;
        callback(ERROR_SUCCESS, context, value);
    }
};

Browse browse;
Resolve resolve;
int browseStops{}, resolveStops{};
bool inlineBrowse{}, inlineResolve{}, delayedCancel{}, failBrowse{}, failResolve{};

DNS_STATUS WINAPI start_browse(PDNS_SERVICE_BROWSE_REQUEST request, PDNS_SERVICE_CANCEL cancel) {
    require(request->InterfaceIndex == 7 && request->Version == DNS_QUERY_REQUEST_VERSION1
        && std::wstring_view(request->QueryName) == windowsDiscoveryType, "scoped service browse");
    if (failBrowse) return ERROR_NOT_SUPPORTED;
    browse = {request->pBrowseCallback, request->pQueryContext, cancel};
    if (inlineBrowse) browse.announce();
    return DNS_REQUEST_PENDING;
}
DNS_STATUS WINAPI stop_browse(PDNS_SERVICE_CANCEL cancel) {
    require(browse.cancellation == cancel, "exact browse cancellation");
    ++browseStops;
    if (!delayedCancel) browse.callback(ERROR_CANCELLED, browse.context, nullptr);
    return ERROR_SUCCESS;
}
DNS_STATUS WINAPI start_resolve(PDNS_SERVICE_RESOLVE_REQUEST request, PDNS_SERVICE_CANCEL cancel) {
    require(request->InterfaceIndex == 7 && request->Version == DNS_QUERY_REQUEST_VERSION1
        && std::wstring_view(request->QueryName) == service, "scope resolves to the same interface");
    if (failResolve) return ERROR_NOT_SUPPORTED;
    resolve = {request->pResolveCompletionCallback, request->pQueryContext, cancel};
    if (inlineResolve) resolve.answer();
    return DNS_REQUEST_PENDING;
}
DNS_STATUS WINAPI stop_resolve(PDNS_SERVICE_CANCEL cancel) {
    require(resolve.cancellation == cancel, "exact resolve cancellation");
    ++resolveStops;
    if (!delayedCancel) resolve.callback(ERROR_CANCELLED, resolve.context, nullptr);
    return ERROR_SUCCESS;
}
WindowsDiscoveryNetwork isolated_network() {
    return {{7}, {"192.0.2.1", "2001:db8::1"}};
}
WindowsDiscoveryApi isolated_api() {
    return {start_browse, stop_browse, start_resolve, stop_resolve, isolated_network};
}

void callback_lifetime() {
    WindowsDiscoveryBrowser session(isolated_api());
    failBrowse = true;
    require(!session.start() && !session.active(), "immediate WinDNS failure");
    failBrowse = false;
    inlineBrowse = true;
    delayedCancel = true;
    require(session.start() && session.poll().empty(), "pending resolution");
    const auto oldLookup = resolve;
    const auto oldBrowse = browse;
    session.cancel();
    require(browseStops == 1 && resolveStops == 1, "cancel both pending calls");
    inlineBrowse = false;
    require(session.start(), "next generation can start before retired callbacks");
    std::thread late([oldLookup, oldBrowse] {
        oldLookup.answer();
        oldBrowse.announce();
        oldBrowse.callback(ERROR_CANCELLED, oldBrowse.context, nullptr);
        oldBrowse.announce();
    });
    late.join();
    require(session.poll().empty(), "retired service cannot repopulate the list");
    delayedCancel = false;
    browse.announce();
    require(session.poll().empty(), "active resolution");
    const auto retired = resolve;
    browse.announce(0);
    require(session.poll().empty() && resolveStops == 2, "goodbye cancels an in-flight lookup");
    retired.answer();
    require(session.poll().empty(), "delayed callback after goodbye");
    browse.announce();
    static_cast<void>(session.poll());
    resolve.answer("192.0.2.1");
    require(session.poll().empty(), "never list the local machine");
    browse.announce(0);
    browse.announce();
    static_cast<void>(session.poll());
    resolve.answer("127.0.0.1");
    require(session.poll().empty(), "never list loopback");
    browse.announce(0);
    browse.announce();
    static_cast<void>(session.poll());
    resolve.answer();
    auto rows = session.poll();
    require(rows.size() == 1 && rows.front().endpoint == L"192.0.2.5:8894",
        "resolved address preserves the service port");
    browse.callback(ERROR_NOT_READY, browse.context, nullptr);
    require(!session.take(rows.front()) && session.poll().empty() && !session.active(),
        "a failed interface cannot populate the edit");
    inlineBrowse = true;
    inlineResolve = true;
    for (int i = 0; i < 120; ++i) {
        require(session.start(), "terminal callbacks release request capacity");
        failResolve = i % 2 == 0;
        rows = session.poll();
        require(rows.size() == (failResolve ? 0U : 1U), "inline or failed resolution");
        session.cancel();
    }
    failResolve = false;
}

void address_only_window() {
    const auto panel = CreateWindowExW(WS_EX_CONTROLPARENT, L"STATIC", L"QA discovery fixture",
        WS_OVERLAPPEDWINDOW, 0, 0, 720, 400, nullptr, nullptr, GetModuleHandleW(nullptr), nullptr);
    require(panel != nullptr, "owned test window");
    WindowsSourceView view;
    int shares = 0, stops = 0;
    require(view.create_controls(panel, [&](auto) { ++shares; }, [&] { ++stops; }), "owned Source controls");
    view.update_controls({}, false);
    const auto edit = GetDlgItem(panel, WindowsSourceView::endpointControl);
    const auto lookup = GetDlgItem(panel, WindowsSourceView::discoveryControl);
    require(lookup && IsWindowEnabled(lookup), "explicit Standard lookup button");
    SetWindowTextW(edit, L"manual.local");
    ShowWindow(panel, SW_SHOWNOACTIVATE);
    WindowsDiscoveryWindow window(isolated_api());
    require(window.open(edit), "native modeless list");
    const auto choose = [&] {
        SendMessageW(window.hwnd(), WM_TIMER, 1, 0);
        const auto list = GetDlgItem(window.hwnd(), WindowsDiscoveryWindow::listControl);
        require(SendMessageW(list, LB_GETCOUNT, 0, 0) == 1, "only the isolated service is shown");
        SendMessageW(list, LB_SETCURSEL, 0, 0);
        SendMessageW(window.hwnd(), WM_COMMAND,
            MAKEWPARAM(WindowsDiscoveryWindow::listControl, LBN_SELCHANGE), reinterpret_cast<LPARAM>(list));
        require(IsWindowEnabled(GetDlgItem(window.hwnd(), WindowsDiscoveryWindow::useControl)),
            "selecting a row enables the address action");
    };
    const auto use = [&] {
        SendMessageW(GetDlgItem(window.hwnd(), WindowsDiscoveryWindow::useControl), BM_CLICK, 0, 0);
    };
    const auto key = [&](HWND target, WPARAM value) {
        MSG message{};
        message.hwnd = target;
        message.message = WM_KEYDOWN;
        message.wParam = value;
        const auto root = GetAncestor(target, GA_ROOT);
        require(root == window.hwnd() && root != panel, "owned popup is its own dialog root");
        require(IsDialogMessageW(root, &message) != FALSE, "dialog keyboard dispatch");
    };
    const auto address = [&] {
        wchar_t value[128]{};
        GetWindowTextW(edit, value, 128);
        return std::wstring(value);
    };
    choose();
    const auto list = GetDlgItem(window.hwnd(), WindowsDiscoveryWindow::listControl);
    const auto action = GetDlgItem(window.hwnd(), WindowsDiscoveryWindow::useControl);
    browse.announce();
    SendMessageW(window.hwnd(), WM_TIMER, 1, 0);
    require(SendMessageW(list, LB_GETCURSEL, 0, 0) == 0, "a repeated PTR preserves user selection");
    SetFocus(list);
    key(list, VK_TAB);
    require(GetFocus() == action && GetNextDlgTabItem(window.hwnd(), action, TRUE) == list,
        "Tab moves to the address action and reverse navigation returns to the list");
    browse.announce(120, true);
    use();
    require(window.hwnd() && address() == L"manual.local", "selection retired before the next timer tick");
    key(list, VK_ESCAPE);
    require(!window.hwnd() && address() == L"manual.local", "cancel preserves manual entry");
    require(window.open(edit), "repeat user lookup");
    choose();
    const auto nextList = GetDlgItem(window.hwnd(), WindowsDiscoveryWindow::listControl);
    SetFocus(nextList);
    key(nextList, VK_RETURN);
    require(!window.hwnd() && address() == L"192.0.2.5:8894" && shares == 0 && stops == 0,
        "selecting a hint only populates the address");
    failBrowse = true;
    require(window.open(edit), "unavailable lookup still explains manual entry");
    failBrowse = false;
    require(window.open(edit), "an explicit click retries an unavailable lookup");
    choose();
    view.update_controls({}, true);
    SendMessageW(window.hwnd(), WM_TIMER, 1, 0);
    require(!window.hwnd() && !IsWindowEnabled(lookup) && shares == 0 && stops == 0,
        "disable editing and stop lookup at role handoff");
    view.destroy_controls();
    DestroyWindow(panel);
}
} // namespace

int main() {
    callback_lifetime();
    address_only_window();
    std::cout << "ok: WinDNS callback lifetime, native list, cancellation, address-only selection\n";
}
