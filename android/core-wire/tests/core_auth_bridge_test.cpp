#include "AndroidAuthBridge.h"

#include <array>
#include <cstdint>

namespace auth = superconnect::android_auth;

int main() {
    const std::array<std::uint8_t, 32> secret{
        0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15,
        16, 17, 18, 19, 20, 21, 22, 23, 24, 25, 26, 27, 28, 29, 30, 31,
    };
    const std::array<std::uint8_t, 32> nonce{
        0, 7, 14, 21, 28, 35, 42, 49, 56, 63, 70, 77, 84, 91, 98, 105,
        112, 119, 126, 133, 140, 147, 154, 161, 168, 175, 182, 189, 196, 203, 210, 217,
    };
    constexpr auto prover = "11111111-1111-4111-8111-111111111111";
    constexpr auto verifier = "22222222-2222-4222-8222-222222222222";
    std::array<std::uint8_t, 32> proof{};
    if (auth::CreateProof(secret, prover, verifier, nonce, &proof) != SC_OK) return 1;
    const std::array<std::uint8_t, 32> expected{
        0x62, 0xf7, 0xda, 0xb1, 0x02, 0x7f, 0x65, 0x1c,
        0x0e, 0xb3, 0x6a, 0xb5, 0x42, 0xa0, 0x9a, 0x5e,
        0xd0, 0x95, 0xa3, 0xce, 0xe2, 0xaf, 0x58, 0x81,
        0x3a, 0x75, 0xa5, 0xdf, 0x62, 0x0d, 0x2f, 0x5c,
    };
    if (proof != expected || auth::VerifyProof(proof, secret, prover, verifier, nonce) != SC_OK) return 2;
    if (auth::ValidatePeerId("peer|bad") == SC_OK) return 3;
    return 0;
}
