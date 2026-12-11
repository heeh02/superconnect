#include "commercial/commercial_grant.hpp"

#include <array>
#include <cstdint>
#include <cstdlib>
#include <string>
#include <vector>

namespace {

std::vector<std::uint8_t> hex(std::string_view value) {
    std::vector<std::uint8_t> output;
    output.reserve(value.size() / 2);
    for (std::size_t index = 0; index + 1 < value.size(); index += 2) {
        output.push_back(static_cast<std::uint8_t>(std::stoul(
            std::string(value.substr(index, 2)), nullptr, 16
        )));
    }
    return output;
}

void require(bool condition) {
    if (!condition) std::abort();
}

}  // namespace

int main() {
    require(superconnect::commercial_verifier_available());
    const std::string token =
        "eyJhbGciOiJFUzI1NiIsInR5cCI6IlNDLUxJQ0VOU0UtdjEiLCJraWQiOiJ0ZXN0LWtleS0xIn0."
        "eyJhdWQiOiJjb20uc3VwZXJjb25uZWN0Lm1hYyIsImNuZiI6IlJFUkVSRVJFUkVSRVJFUkVSRVJF"
        "UkVSRVJFUkVSRVJFUkVSRVJFUkVSRVEiLCJleHAiOjIwMDAwMDAwNjAsImdyYWNlX3VudGlsIjoy"
        "MDAxMjA5NjYwLCJncmFudCI6InN1cHBvcnRlciIsImlhdCI6MTk5OTk5OTk3MCwiaXNzIjoiaHR0"
        "cHM6Ly9saWNlbnNlLnN1cGVyY29ubmVjdC5leGFtcGxlIiwianRpIjoidG9rZW4tMSIsInN1YiI6"
        "ImFjY291bnQtb3BhcXVlLTEiLCJ2ZXIiOjR9."
        "jLfmsBYfXxW2PK8EXne1B2DGAxFYi3lR37xC50dX8Mw10Gh8bl540LPFeTvsVZFP3OoyMqqaWdxK"
        "AKgh7W8ruQ";
    const auto publicKey = hex(
        "041e18532fd4754c02f3041d9c75ceb33b83ffd81ac7ce4fe882ccb1c98bc5896ea46c311c4e"
        "2ff40dd96a3653e6e45445d32dfe486eced75c7a90c6a18881c0a3"
    );
    std::array<std::uint8_t, 32> device{};
    device.fill(0x44);
    const std::vector<std::uint8_t> tokenBytes(token.begin(), token.end());
    const auto verified = superconnect::verify_commercial_grant(
        tokenBytes, publicKey, "https://license.superconnect.example", "com.superconnect.mac",
        device, 2'000'000'000, 2'000'000'000
    );
    require(verified.has_value());
    require(verified->grant == superconnect::CommercialRuntimeGrant::supporter);
    require(!verified->offlineGrace && verified->version == 4);
    device.fill(0x45);
    require(!superconnect::verify_commercial_grant(
        tokenBytes, publicKey, "https://license.superconnect.example", "com.superconnect.mac",
        device, 2'000'000'000, 2'000'000'000
    ).has_value());
    return 0;
}
