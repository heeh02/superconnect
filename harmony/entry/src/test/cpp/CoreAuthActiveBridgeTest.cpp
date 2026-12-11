#include "CoreAuthActiveBridge.h"

#include <algorithm>
#include <array>
#include <cstdint>
#include <cstdio>
#include <string_view>

namespace {

int failures = 0;

void Check(bool condition, const char* name) {
    if (!condition) {
        std::fprintf(stderr, "FAIL: %s\n", name);
        ++failures;
    }
}

uint8_t Nibble(char value) {
    if (value >= '0' && value <= '9') return static_cast<uint8_t>(value - '0');
    if (value >= 'a' && value <= 'f') return static_cast<uint8_t>(value - 'a' + 10);
    return static_cast<uint8_t>(value - 'A' + 10);
}

template<size_t Size>
std::array<uint8_t, Size> Hex(std::string_view value) {
    std::array<uint8_t, Size> output = {};
    Check(value.size() == Size * 2, "hex fixture length");
    if (value.size() != Size * 2) return output;
    for (size_t index = 0; index < Size; ++index) {
        output[index] = static_cast<uint8_t>(
            (Nibble(value[index * 2]) << 4U) | Nibble(value[index * 2 + 1]));
    }
    return output;
}

void TestAuthVectors() {
    using namespace superconnect::auth;
    constexpr std::string_view mac_id = "11111111-1111-4111-8111-111111111111";
    constexpr std::string_view tablet_id = "22222222-2222-4222-8222-222222222222";
    const auto secret = Hex<32>(
        "000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f");
    const auto nonce = Hex<32>(
        "00070e151c232a31383f464d545b626970777e858c939aa1a8afb6bdc4cbd2d9");
    const auto mac_nonce = Hex<32>(
        "000b16212c37424d58636e79848f9aa5b0bbc6d1dce7f2fd08131e29343f4a55");
    const auto expected_mac_proof = Hex<32>(
        "62f7dab1027f651c0eb36ab542a09a5ed095a3cee2af58813a75a5df620d2f5c");
    const auto expected_tablet_proof = Hex<32>(
        "188ff4b69a12bdc145088e9b24d9f6d355607476283fe98067163b6952713165");

    Check(ValidatePeerId(mac_id) == SC_OK, "valid peer id");
    Check(ValidatePeerId("left|right") == SC_INVALID_ARGUMENT, "peer delimiter rejected");
    std::array<uint8_t, 32> mac_proof = {};
    Check(CreateProof(secret, mac_id, tablet_id, nonce, &mac_proof) == SC_OK,
          "Mac proof create status");
    Check(mac_proof == expected_mac_proof, "Mac proof bytes");
    Check(VerifyProof(mac_proof, secret, mac_id, tablet_id, nonce) == SC_OK,
          "Mac proof verify");
    mac_proof[0] ^= 0x80;
    Check(VerifyProof(mac_proof, secret, mac_id, tablet_id, nonce) == SC_AUTHENTICATION_FAILED,
          "tampered proof authentication failure");
    std::array<uint8_t, 32> tablet_proof = {};
    Check(CreateProof(secret, tablet_id, mac_id, mac_nonce, &tablet_proof) == SC_OK,
          "tablet proof create status");
    Check(tablet_proof == expected_tablet_proof, "tablet proof bytes");

    const auto tablet_scalar = Hex<32>(
        "202122232425262728292a2b2c2d2e2f303132333435363738393a3b3c3d3e3f");
    const auto mac_public = Hex<65>(
        "047a593180860c4037c83c12749845c8ee1424dd297fadcb895e358255d2c7d2"
        "b2a8ca25580f2626fe579062ff1b99ff91c24a0da06fb32b5be20148c9249f5650");
    const auto expected_tablet_public = Hex<65>(
        "04c6559d416dfb56af714f146d917c24abf818b2fb121604129649848230a2d2"
        "58b2a6d82dc6c6734cf092ffaa9fc012f10f7008d3952a08d5797e85feaba5d977");
    const auto salt = Hex<16>("000102030405060708090a0b0c0d0e0f");
    const auto expected_key = Hex<32>(
        "595b8d0a0aebccdb07b6b1df3203e7f5bceab45c8c8993937950f5b335fe34a0");
    std::array<uint8_t, 65> tablet_public = {};
    Check(DerivePublicKey(tablet_scalar, &tablet_public) == SC_OK, "P-256 public status");
    Check(tablet_public == expected_tablet_public, "P-256 public bytes");
    std::array<uint8_t, 32> pair_key = {};
    Check(DerivePairKey(tablet_scalar, mac_public, salt, &pair_key) == SC_OK,
          "ECDH/HKDF status");
    Check(pair_key == expected_key, "ECDH/HKDF bytes");

    const auto aead_nonce = Hex<12>("000102030405060708090a0b");
    const auto expected_sealed = Hex<48>(
        "1fdeff46731585cafb65684d4c747007a2e19ca418a94ed9caccb54ba11dbf2b"
        "1559f7938ef9c43c7318cf8902a35421");
    std::array<uint8_t, 48> sealed = {};
    Check(SealPairSecret(secret, pair_key, aead_nonce, &sealed) == SC_OK,
          "AES-GCM seal status");
    Check(sealed == expected_sealed, "AES-GCM seal bytes");
    std::array<uint8_t, 32> opened = {};
    Check(OpenPairSecret(sealed, pair_key, aead_nonce, &opened) == SC_OK,
          "AES-GCM open status");
    Check(opened == secret, "AES-GCM open bytes");
    sealed.back() ^= 1;
    opened.fill(0x5a);
    Check(OpenPairSecret(sealed, pair_key, aead_nonce, &opened) == SC_AUTHENTICATION_FAILED,
          "tampered seal authentication failure");
    Check(std::all_of(opened.begin(), opened.end(),
                      [](uint8_t byte) { return byte == 0x5a; }),
          "failed open does not partially write");
}

} // namespace

int main() {
    Check(sc_harmony_auth_active_marker_v1() == SC_API_VERSION_V1, "active auth ABI marker");
    TestAuthVectors();
    if (failures == 0) std::puts("PASS: Harmony active Rust authentication bridge");
    return failures == 0 ? 0 : 1;
}
