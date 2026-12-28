#include "win/windows_discovery_catalog.hpp"

#include <cstdlib>
#include <iostream>

namespace {
void require(bool condition, const char* why) {
    if (!condition) { std::cerr << why << '\n'; std::exit(1); }
}
}

int main() {
    using namespace superconnect;
    using namespace std::chrono_literals;
    constexpr auto name = L"Tablet._superconnect._tcp.local.";
    constexpr auto other = L"Tablet._SUPERCONNECT._TCP.LOCAL";
    const WindowsDiscoveryCatalog::Time now{};
    WindowsDiscoveryCatalog catalog;
    catalog.begin(1, now);
    for (auto invalid : {L"", L"_superconnect._tcp.local", L"._superconnect._tcp.local",
                         L"Tablet._other._tcp.local", L"Tablet._superconnect._tcp.local.example",
                         L"Tab\nlet._superconnect._tcp.local", L"Tab\u202elet._superconnect._tcp.local"})
        catalog.observe(1, 4, invalid, 120, now);
    catalog.observe(1, 0, name, 120, now);
    catalog.observe(9, 4, name, 120, now);
    require(!catalog.next(now), "only scoped, current receiver services enter resolution");
    catalog.observe(1, 4, name, 120, now);
    auto old = catalog.next(now);
    require(old && !catalog.next(now), "resolve an observed instance once");
    catalog.observe(1, 4, name, 0, now);
    catalog.resolve(*old, name, 4, 8893, {"192.0.2.3"}, now);
    require(!catalog.contains(*old, now) && catalog.choices(now).empty(), "late resolution after goodbye");
    catalog.observe(1, 4, name, 120, now);
    auto changed = catalog.next(now);
    catalog.observe(1, 4, other, 120, now);
    require(changed && !catalog.next(now) && catalog.contains(*changed, now),
        "a repeated PTR preserves an in-flight lookup without spending another request");
    catalog.observe(1, 4, name, 0, now);
    catalog.observe(1, 4, name, 120, now);
    auto current = catalog.next(now);
    require(current && changed != current, "reappearance after a goodbye retires the old lookup");
    catalog.resolve(*changed, name, 4, 8888, {"192.0.2.9"}, now);
    catalog.resolve(*current, name, 5, 8888, {"192.0.2.9"}, now);
    catalog.resolve(*current, L"Other._superconnect._tcp.local", 4, 8888, {"192.0.2.9"}, now);
    catalog.resolve(*current, name, 4, 0, {"192.0.2.9"}, now);
    catalog.resolve(*current, name, 4, 8888, {"dead.beef", "bad", "::/0", "fe80::1%4"}, now);
    require(catalog.choices(now).empty(), "wrong interface, service, address or port is not a hint");
    catalog.resolve(*current, name, 4, 8893, {"192.0.2.3", "192.0.2.3", "2001:db8::1"}, now);
    auto rows = catalog.choices(now);
    require(rows.size() == 2 && rows[0].endpoint == L"192.0.2.3:8893"
        && rows[1].endpoint == L"[2001:db8::1]:8893" && rows[0].label == L"Tablet",
        "no TXT required, preserve actual port and both addresses");
    for (int i = 0; i < 100; ++i) catalog.observe(1, 4, other, 120, now);
    require(catalog.choices(now) == rows && !catalog.next(now),
        "normal announcements keep the resolved row and its selection stable");
    catalog.observe(1, 5, name, 1, now);
    auto second = catalog.next(now);
    require(second && second->interfaceIndex == 5, "same name on different interfaces is distinct");
    catalog.resolve(*second, name, 5, 8894, {"192.0.2.4"}, now);
    require(catalog.choices(now).size() == 3, "keep distinct services");
    catalog.retire_interface(9, 4);
    require(catalog.choices(now).size() == 3, "a stale interface error cannot erase current rows");
    catalog.retire_interface(1, 4);
    require(!catalog.take(rows.front(), now) && catalog.choices(now).size() == 1,
        "removing one interface cannot select its stale row or remove another");
    catalog.observe(1, 5, name, 1, now + 500ms);
    require(catalog.choices(now + 1s).size() == 1 && catalog.choices(now + 1500ms).empty(),
        "repeated PTR extends only the service TTL");
    catalog.cancel();
    catalog.begin(2, now + 2s);
    catalog.resolve(*second, name, 5, 8894, {"192.0.2.4"}, now + 2s);
    catalog.observe(1, 4, name, 120, now + 2s);
    require(!catalog.next(now + 2s) && catalog.choices(now + 2s).empty(), "generation fence after cancel");
    catalog.observe(2, 5, name, 120, now + 2s);
    auto final = catalog.next(now + 2s);
    require(final.has_value(), "new generation accepts fresh records");
    catalog.resolve(*final, name, 0, 8892, {"192.0.2.5"}, now + 2s);
    rows = catalog.choices(now + 2s);
    require(rows.size() == 1, "request interface scopes unindexed WinDNS response");
    auto altered = rows.front();
    altered.endpoint = L"192.0.2.6:8892";
    require(!catalog.take(altered, now + 2s)
        && catalog.take(rows.front(), now + 2s) == L"192.0.2.5:8892"
        && !catalog.take(rows.front(), now + 2s), "selection is exact, one-shot and address-only");
    catalog.begin(3, now);
    for (unsigned i = 0; i < 100; ++i)
        catalog.observe(3, i + 1, name, 120, now);
    std::size_t count = 0;
    while (catalog.next(now)) ++count;
    require(count == WindowsDiscoveryCatalog::maxServices, "candidate memory is bounded");
    for (unsigned i = 0; i < 100; ++i) {
        catalog.observe(3, 1, name, 0, now);
        catalog.observe(3, 1, name, 120, now);
        if (catalog.next(now)) ++count;
    }
    require(count == WindowsDiscoveryCatalog::maxResolutions, "bounded lifetime resolution budget");
    require(!catalog.active(now + WindowsDiscoveryCatalog::duration), "search expires without user input");
    std::cout << "ok: scoped browse, resolution, loss, address selection, cancellation and limits\n";
}
