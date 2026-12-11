#include "win/windows_source_endpoint_text.hpp"

#include <cstdlib>
#include <iostream>
#include <string_view>

namespace {

void require(bool condition, std::string_view message) {
    if (condition) return;
    std::cerr << "windows_source_endpoint_text_tests: " << message << '\n';
    std::exit(1);
}

void accepts(std::string_view input, std::string_view host, std::uint16_t port) {
    const auto parsed = superconnect::parse_windows_source_endpoint_text(input);
    require(parsed.has_value(), "valid endpoint rejected");
    require(parsed->host == host, "endpoint host mismatch");
    require(parsed->port == port, "endpoint port mismatch");
}

void rejects(std::string_view input) {
    require(!superconnect::parse_windows_source_endpoint_text(input),
            "invalid endpoint accepted");
}

}  // namespace

int main() {
    accepts("192.168.1.20", "192.168.1.20", 8888);
    accepts("receiver.local", "receiver.local", 8888);
    accepts("127.0.0.1:8891", "127.0.0.1", 8891);
    accepts("receiver.local:65535", "receiver.local", 65535);
    accepts("::1", "::1", 8888);
    accepts("2001:db8::25", "2001:db8::25", 8888);
    accepts("[::1]", "::1", 8888);
    accepts("[::1]:8891", "::1", 8891);
    accepts("[2001:db8::25]:443", "2001:db8::25", 443);

    rejects("");
    rejects(" receiver.local");
    rejects("receiver.local ");
    rejects("receiver.local:");
    rejects("receiver.local:0");
    rejects("receiver.local:65536");
    rejects("receiver.local:+8888");
    rejects("receiver.local:88x8");
    rejects("127.0.0.999");
    rejects("[::1");
    rejects("[::1]suffix");
    rejects("[::1]:8891:9");

    require(!superconnect::parse_windows_source_endpoint_text("receiver.local", 0),
            "zero default port accepted");
    std::cout << "PASS: Windows Source endpoint text preserves port 8888 and validates explicit ports\n";
    return 0;
}
