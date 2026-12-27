#include "core/frame_codec.hpp"
#include "core/input_codec.hpp"
#include "core/control_json.hpp"
#include "core/received_video_access_unit.hpp"
#include "core/receiver_session.hpp"
#include "core/receiver_session_handshake_timer.hpp"

#ifdef SUPERCONNECT_HAS_RUST_AUTH_V1
#include "core/rust_auth_v1.hpp"
#endif

#if defined(_WIN32) && defined(SUPERCONNECT_HAS_RUST_AUTH_V1)
#include "win/cng_receiver_authenticator.hpp"
#include <windows.h>
#include <shlobj.h>
#include <fstream>
#endif

#include <array>
#include <algorithm>
#include <chrono>
#include <cstdlib>
#include <iostream>
#include <memory>
#include <span>
#include <string_view>
#include <vector>

namespace {

void require(bool condition, std::string_view message) {
    if (!condition) {
        std::cerr << "FAIL: " << message << '\n';
        std::exit(1);
    }
}

void frame_codec_tests() {
    using namespace superconnect;
    const std::vector<std::uint8_t> payload{'h', 'i'};
    const std::vector<std::uint8_t> expected{0, 0, 2, 0, 0, 0, 'h', 'i'};
    require(encode_frame(Channel::control, 0, payload) == expected, "golden frame encode");

    FrameDecoder decoder;
    std::vector<Frame> output;
    for (const auto byte : expected) {
        const std::uint8_t one[] = {byte};
        auto frames = decoder.push(one);
        output.insert(output.end(), frames.begin(), frames.end());
    }
    require(output.size() == 1 && output[0].channel == 0 && output[0].payload == payload
                && decoder.push(std::span<const std::uint8_t>{}).empty(),
            "fragmented frame and no-frame behavior");

    const auto empty = encode_frame(Channel::input, 0, {});
    std::vector<std::uint8_t> coalesced = expected;
    coalesced.insert(coalesced.end(), empty.begin(), empty.end());
    output = decoder.push(coalesced);
    require(output.size() == 2
                && output[1].channel == static_cast<std::uint8_t>(Channel::input)
                && output[1].payload.empty(), "coalesced frames preserve empty payload");

    const std::vector<std::uint8_t> oversizedHeader{0, 0, 1, 0, 0, 1};
    bool rejectedOversized = false;
    try {
        decoder.push(oversizedHeader);
    } catch (const std::length_error&) {
        rejectedOversized = true;
    }
    require(rejectedOversized, "oversized frame rejected");
    output = decoder.push(expected);
    require(output.size() == 1 && output.front().payload == payload,
            "decoder automatically recovers after oversized frame");

    const std::vector<std::uint8_t> resetPayload{
        '{', '"', 't', 'y', 'p', 'e', '"', ':', '"', 'i', 'n', 'p', 'u', 't', '_',
        'r', 'e', 's', 'e', 't', '"', ',', '"', 'r', 'e', 'a', 's', 'o', 'n', '"',
        ':', '"', 'r', 'i', 'g', 'h', 't', '_', 'a', 'l', 't', '"', '}',
    };
    const auto resetFrame = encode_frame(Channel::control, 0, resetPayload);
    require(resetFrame.size() == kFrameHeaderSize + 43 && resetFrame[2] == 43,
            "input_reset reliable CONTROL golden frame");
}

void receiver_session_handshake_timer_tests() {
    using namespace superconnect;
    using Clock = ReceiverSessionHandshakeTimer::Clock;
    const auto start = Clock::time_point{};
    ReceiverSessionHandshakeTimer timer(std::chrono::milliseconds(30));
    const ReceiverSessionTimerContext first{81, 9};
    require(timer.arm(first, start), "one-shot Session timer arms once");
    require(!timer.arm({81, 10}, start), "duplicate Session timer arm is rejected");
    require(!timer.take_expired(start + std::chrono::milliseconds(29)).has_value(),
            "monotonic Session timer does not fire before its deadline");
    require(timer.take_expired(start + std::chrono::milliseconds(30)) == first
                && !timer.take_expired(start + std::chrono::seconds(1)).has_value(),
            "monotonic Session timer fires exactly once");

    ReceiverSessionHandshakeTimer enrollmentTimer(std::chrono::milliseconds(30));
    const ReceiverSessionTimerContext enrollment{82, 11};
    const auto consentDeadline = start + std::chrono::milliseconds(75);
    require(enrollmentTimer.arm(enrollment, start),
            "enrollment Session timer arms before consent");

    ReceiverSessionHandshakeTimer elapsedTimer(std::chrono::milliseconds(30));
    const ReceiverSessionTimerContext elapsed{84, 13};
    require(elapsedTimer.arm(elapsed, start), "short Session timer arms before consent");
    require(!elapsedTimer.extend_to_deadline(
                elapsed, consentDeadline, start + std::chrono::milliseconds(31))
                && elapsedTimer.take_expired(start + std::chrono::milliseconds(31)) == elapsed
                && !elapsedTimer.take_expired(start + std::chrono::seconds(1)).has_value(),
            "expired original timer cannot be revived and still fires once with its identity");

    require(!enrollmentTimer.extend_to_deadline(
                {81, 11}, consentDeadline, start + std::chrono::milliseconds(10))
                && !enrollmentTimer.extend_to_deadline(
                    {82, 12}, consentDeadline, start + std::chrono::milliseconds(10))
                && !enrollmentTimer.extend_to_deadline(
                    enrollment, consentDeadline, consentDeadline),
            "wrong generation/token or expired deadline cannot extend a Session timer");
    require(enrollmentTimer.extend_to_deadline(
                enrollment, consentDeadline, start + std::chrono::milliseconds(20)),
            "matching enrollment timer extends to the admission consent deadline");
    require(!enrollmentTimer.take_expired(start + std::chrono::milliseconds(30)).has_value()
                && !enrollmentTimer.take_expired(start + std::chrono::milliseconds(74)).has_value(),
            "extended Session timer remains live after its original 30ms deadline");
    require(enrollmentTimer.take_expired(consentDeadline) == enrollment
                && !enrollmentTimer.take_expired(start + std::chrono::seconds(1)).has_value(),
            "extended timer returns its original generation/token exactly once");

    ReceiverSessionHandshakeTimer closedTimer(std::chrono::milliseconds(30));
    const ReceiverSessionTimerContext closedContext{83, 12};
    require(closedTimer.arm(closedContext, start), "Session timer arms before close");
    closedTimer.close();
    require(!closedTimer.extend_to_deadline(closedContext, consentDeadline, start),
            "closed Session timer rejects deadline extension");

    require(timer.arm({81, 10}, start), "retired Session timer can arm a new token");
    timer.cancel({81, 10});
    require(!timer.take_expired(start + std::chrono::seconds(1)).has_value(),
            "Session timer cancel suppresses a late callback");
    require(timer.arm({81, 11}, start), "Session timer arms before owner close");
    timer.close();
    timer.close();
    require(!timer.take_expired(start + std::chrono::seconds(1)).has_value()
                && !timer.arm({81, 12}, start),
            "Session timer close suppresses late callbacks and re-arm");
}

void input_codec_tests() {
    using namespace superconnect;
    const InputEvent event{
        .type = InputType::touchUp,
        .tool = InputTool::eraser,
        .buttons = 3,
        .flags = 5,
        .timestampMs = 1'234'567'890'123ULL,
        .x = 0.5F,
        .y = 0.25F,
        .pressure = 0.75F,
        .tiltX = 10.0F,
        .tiltY = -20.0F,
        .scrollX = 3.5F,
        .scrollY = -7.25F,
        .keyCode = 0x1234,
        .pointerId = 0x5678,
    };
    const std::array<std::uint8_t, kInputRecordSize> golden{
        0x02, 0x02, 0x03, 0x05, 0xcb, 0x04, 0xfb, 0x71, 0x1f, 0x01, 0x00,
        0x00, 0x00, 0x00, 0x00, 0x3f, 0x00, 0x00, 0x80, 0x3e, 0x00, 0x00,
        0x40, 0x3f, 0x00, 0x00, 0x20, 0x41, 0x00, 0x00, 0xa0, 0xc1, 0x00,
        0x00, 0x60, 0x40, 0x00, 0x00, 0xe8, 0xc0, 0x34, 0x12, 0x78, 0x56,
    };
    const auto encoded = encode_input(event);
    require(encoded.has_value() && *encoded == golden, "INPUT golden vector encode");

    auto invalid = event;
    invalid.tool = static_cast<InputTool>(0xff);
    require(!encode_input(invalid).has_value(), "invalid INPUT fails closed before send");

    InputEvent movement;
    movement.type = InputType::hover;
    movement.tool = InputTool::mouse;
    require(is_replaceable_input(movement), "button-free movement is replaceable");
    movement.buttons = 1;
    require(!is_replaceable_input(movement), "pressed movement preserves ordering");
    movement.buttons = 0;
    movement.type = InputType::keyUp;
    require(!is_replaceable_input(movement), "key edge is never replaceable");
    movement.type = InputType::hover;
    movement.tool = static_cast<InputTool>(0xff);
    require(!is_replaceable_input(movement), "invalid INPUT is never replaceable");
}

void received_video_access_unit_tests() {
    using namespace superconnect;
    const std::vector<std::uint8_t> annexB{0x00, 0x00, 0x00, 0x01, 0x65};
    const auto decoded = decode_received_video_access_unit(annexB, 0x01);
    require(decoded.has_value(), "legacy Annex-B compatibility payload accepted");
    require(decoded->keyframe && !decoded->metadataPresent,
            "legacy keyframe compatibility flags preserved");
    require(decoded->payload.size() == annexB.size()
                && std::equal(decoded->payload.begin(), decoded->payload.end(), annexB.begin()),
            "legacy compatibility payload remains byte exact");

    const std::array<std::uint8_t, 3> malformedMetadata{0x53, 0x4d, 0x00};
    require(!decode_received_video_access_unit(malformedMetadata, 0).has_value(),
            "canonical video metadata adapter fails closed on malformed SM metadata");
}

void control_json_tests() {
    using namespace superconnect::control_json;
    const std::string json =
        R"({"type":"hello","deviceName":"Windows \"Desk\"","n":-42,"enabled":true})";
    require(string(json, "type") == "hello", "JSON string field");
    require(string(json, "deviceName") == "Windows \"Desk\"", "JSON escaped string");
    require(integer(json, "n") == -42, "JSON integer field");
    require(superconnect::control_json::boolean(json, "enabled") == true, "JSON boolean field");
    require(escape("a\"b\n") == "a\\\"b\\n", "JSON escaping");
    require(
        string(R"({"note":"\"type\":\"auth\"","type":"hello"})", "type") == "hello",
        "JSON field lookup ignores key text inside values"
    );
    require(
        !string(R"({"type":"hello","type":"auth"})", "type"),
        "JSON duplicate security-sensitive fields are rejected"
    );
    require(!integer(R"({"n":12oops})", "n"), "JSON integer consumes the complete token");
    require(!integer(R"({"n":01})", "n"), "JSON integer rejects a leading zero");
    require(!superconnect::control_json::boolean(R"({"enabled":trueish})", "enabled"), "JSON boolean consumes the complete token");
    require(
        string(R"({"caps":{"type":"nested"},"type":"hello"})", "type") == "hello",
        "JSON field lookup is top-level only"
    );
    require(
        object(R"({"capabilityEnvelope":{"kind":"offer","nested":{"v":1}}})",
               "capabilityEnvelope")
            == R"({"kind":"offer","nested":{"v":1}})",
        "JSON object field preserves the exact bounded envelope"
    );
    require(
        !object(R"({"capabilityEnvelope":{},"capabilityEnvelope":{}})",
                "capabilityEnvelope"),
        "duplicate capability envelope objects are rejected"
    );
    require(
        member_count(R"({"capabilityNegotiationVersion":"1"})",
                     "capabilityNegotiationVersion") == 1,
        "JSON member count distinguishes malformed typed values from absence"
    );
}

#ifdef SUPERCONNECT_HAS_RUST_AUTH_V1
std::vector<std::uint8_t> auth_hex(std::string_view input) {
    const auto nibble = [](char value) -> std::uint8_t {
        if (value >= '0' && value <= '9') return static_cast<std::uint8_t>(value - '0');
        if (value >= 'a' && value <= 'f') {
            return static_cast<std::uint8_t>(value - 'a' + 10);
        }
        return static_cast<std::uint8_t>(value - 'A' + 10);
    };
    std::vector<std::uint8_t> output;
    output.reserve(input.size() / 2);
    for (std::size_t index = 0; index < input.size(); index += 2) {
        output.push_back(static_cast<std::uint8_t>(
            (nibble(input[index]) << 4) | nibble(input[index + 1])));
    }
    return output;
}

template<std::size_t Size>
bool auth_bytes_equal(
    const std::array<std::uint8_t, Size>& actual,
    std::span<const std::uint8_t> expected
) {
    return actual.size() == expected.size()
        && std::equal(actual.begin(), actual.end(), expected.begin());
}

void rust_auth_v1_known_answer_tests() {
    using namespace superconnect;
    require(RustAuthV1::runtime_available(), "Rust auth_v1 runtime symbols are linked");
    constexpr std::string_view macId = "11111111-1111-4111-8111-111111111111";
    constexpr std::string_view windowsId = "22222222-2222-4222-8222-222222222222";
    const auto secret = auth_hex(
        "000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f");
    const auto nonce = auth_hex(
        "00070e151c232a31383f464d545b626970777e858c939aa1a8afb6bdc4cbd2d9");
    const auto macNonce = auth_hex(
        "000b16212c37424d58636e79848f9aa5b0bbc6d1dce7f2fd08131e29343f4a55");
    const auto proofMac = auth_hex(
        "62f7dab1027f651c0eb36ab542a09a5ed095a3cee2af58813a75a5df620d2f5c");
    const auto proofWindows = auth_hex(
        "188ff4b69a12bdc145088e9b24d9f6d355607476283fe98067163b6952713165");

    require(RustAuthV1::validate_peer_id(macId), "Rust auth accepts canonical Mac peer ID");
    require(!RustAuthV1::validate_peer_id("left|right"), "Rust auth rejects peer delimiter");
    const auto createdMac = RustAuthV1::create_proof(secret, macId, windowsId, nonce);
    require(createdMac && auth_bytes_equal(createdMac.bytes, proofMac),
            "Rust auth Mac proof matches auth-vectors.json");
    const auto createdWindows = RustAuthV1::create_proof(
        secret, windowsId, macId, macNonce);
    require(createdWindows && auth_bytes_equal(createdWindows.bytes, proofWindows),
            "Rust auth Windows proof matches auth-vectors.json");
    require(RustAuthV1::verify_proof(proofMac, secret, macId, windowsId, nonce)
                == RustAuthV1Status::success,
            "Rust auth verifies canonical proof");
    auto tamperedProof = proofMac;
    tamperedProof[0] ^= 0x80;
    require(RustAuthV1::verify_proof(tamperedProof, secret, macId, windowsId, nonce)
                == RustAuthV1Status::authenticationFailed,
            "Rust auth reports authentication failure without secret detail");
    require(RustAuthV1::verify_proof(proofMac, secret, "left|right", windowsId, nonce)
                == RustAuthV1Status::invalidArgument,
            "Rust auth rejects malformed proof identity");
    const std::array<std::uint8_t, 31> shortNonce{};
    const auto rejectedProof = RustAuthV1::create_proof(
        secret, macId, windowsId, shortNonce);
    require(rejectedProof.status == RustAuthV1Status::invalidArgument
                && std::all_of(rejectedProof.bytes.begin(), rejectedProof.bytes.end(),
                               [](std::uint8_t byte) { return byte == 0; }),
            "Rust auth rejects wrong lengths without partial output");

    const auto macPublic = auth_hex(
        "047a593180860c4037c83c12749845c8ee1424dd297fadcb895e358255d2c7d2"
        "b2a8ca25580f2626fe579062ff1b99ff91c24a0da06fb32b5be20148c9249f5650");
    const auto tabletPublic = auth_hex(
        "04c6559d416dfb56af714f146d917c24abf818b2fb121604129649848230a2d2"
        "58b2a6d82dc6c6734cf092ffaa9fc012f10f7008d3952a08d5797e85feaba5d977");
    const auto salt = auth_hex("000102030405060708090a0b0c0d0e0f");
    const auto expectedKey = auth_hex(
        "595b8d0a0aebccdb07b6b1df3203e7f5bceab45c8c8993937950f5b335fe34a0");
    const auto publicKey = RustAuthV1::public_key(secret);
    require(publicKey && auth_bytes_equal(publicKey.bytes, macPublic),
            "Rust auth P-256 public key matches auth-vectors.json");
    const std::array<std::uint8_t, 32> invalidScalar{};
    const auto rejectedPublic = RustAuthV1::public_key(invalidScalar);
    require(!rejectedPublic
                && std::all_of(rejectedPublic.bytes.begin(), rejectedPublic.bytes.end(),
                               [](std::uint8_t byte) { return byte == 0; }),
            "Rust auth rejects an invalid private scalar without partial output");
    const auto pairKey = RustAuthV1::derive_pair_key(secret, tabletPublic, salt);
    require(pairKey && auth_bytes_equal(pairKey.bytes, expectedKey),
            "Rust auth ECDH/HKDF matches auth-vectors.json");

    const auto aeadNonce = auth_hex("000102030405060708090a0b");
    const auto expectedSealed = auth_hex(
        "1fdeff46731585cafb65684d4c747007a2e19ca418a94ed9caccb54ba11dbf2b"
        "1559f7938ef9c43c7318cf8902a35421");
    const auto sealed = RustAuthV1::seal_pair_secret(secret, pairKey.bytes, aeadNonce);
    require(sealed && auth_bytes_equal(sealed.bytes, expectedSealed),
            "Rust auth AES-GCM seal matches auth-vectors.json");
    const auto opened = RustAuthV1::open_pair_secret(sealed.bytes, pairKey.bytes, aeadNonce);
    require(opened && auth_bytes_equal(opened.bytes, secret),
            "Rust auth AES-GCM open recovers the fixed pair secret");
    auto tamperedSealed = expectedSealed;
    tamperedSealed.back() ^= 0x01;
    const auto rejectedOpen = RustAuthV1::open_pair_secret(
        tamperedSealed, pairKey.bytes, aeadNonce);
    require(rejectedOpen.status == RustAuthV1Status::authenticationFailed,
            "Rust auth open rejects a tampered tag");
    require(std::all_of(rejectedOpen.bytes.begin(), rejectedOpen.bytes.end(),
                        [](std::uint8_t byte) { return byte == 0; }),
            "Rust auth failure returns no secret bytes");
}
#endif

#if defined(_WIN32) && defined(SUPERCONNECT_HAS_RUST_AUTH_V1)
void test_peer_store() {
    using Store = superconnect::WindowsPeerSecretStore;
    GUID id{};
    wchar_t suffix[40]{};
    require(SUCCEEDED(CoCreateGuid(&id)) && StringFromGUID2(id, suffix, 40) == 39,
            "isolated credential directory ID");
    PWSTR local = nullptr;
    require(SUCCEEDED(SHGetKnownFolderPath(FOLDERID_LocalAppData, 0, nullptr, &local)),
            "resolve test user app data");
    const std::filesystem::path relative = std::wstring(L"Superconnect-Test-") + suffix;
    const auto directory = std::filesystem::path(local) / relative;
    CoTaskMemFree(local);
    require(std::filesystem::create_directory(directory), "fresh store for fixture only");
    const auto path = directory / L"source.bin";
    std::vector<std::uint8_t> first(SC_AUTH_PAIR_SECRET_BYTES, 12);
    std::vector<std::uint8_t> second(SC_AUTH_PAIR_SECRET_BYTES, 25);
    Store store(relative);
    require(Store(L"..").load("source").state == Store::LoadState::unavailable
            && !Store(directory).store("source", first), "reject dot and absolute roots");
    require(store.load("source").state == Store::LoadState::missing
            && !store.store("source", {}) && store.store("source", first), "initial protected write");
    require(store.load("source").bytes == first, "per-user DPAPI round trip");
    {
        superconnect::CngReceiverAuthenticator receiver("receiver", {}, relative);
        require(receiver.load_credential("source") == superconnect::ReceiverAuthenticator::CredentialState::present,
                "receiver reads the same protected pairing as the sender");
    }
    const auto handle = CreateFileW(path.c_str(), GENERIC_READ, FILE_SHARE_READ, nullptr,
                                    OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, nullptr);
    require(handle != INVALID_HANDLE_VALUE && !store.store("source", second),
            "denied replace reports failure");
    CloseHandle(handle);
    require(store.load("source").bytes == first, "failed commit preserves previous pairing");
    require(store.store("source", second) && store.load("source").bytes == second,
            "replace commits only a complete file");
    std::ofstream(path, std::ios::binary | std::ios::trunc) << "truncated";
    require(store.load("source").state == Store::LoadState::unavailable,
            "unreadable pairing must not start new enrollment");
    require(!Store(L"..").forget_all() && !Store(directory).forget_all(),
            "forget refuses an invalid or absolute store root");
    const auto preserved = directory / L"notes.txt";
    const auto childDirectory = directory / L"nested";
    const auto childRecord = childDirectory / L"kept.bin";
    std::ofstream(preserved) << "isolated fixture note";
    require(std::filesystem::create_directory(childDirectory), "fresh nested fixture directory");
    std::ofstream(childRecord) << "not a top-level pairing record";
    require(store.store("second", second), "second protected pairing before forget");
    const auto held = CreateFileW(path.c_str(), GENERIC_READ, FILE_SHARE_READ, nullptr,
                                 OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, nullptr);
    require(held != INVALID_HANDLE_VALUE, "hold one disposable record against deletion");
    require(!store.forget_all() && std::filesystem::exists(path),
            "incomplete deletion is reported without claiming revocation");
    CloseHandle(held);
    require(store.forget_all() && store.forget_all()
            && store.load("source").state == Store::LoadState::missing
            && store.load("second").state == Store::LoadState::missing,
            "forget deletes only top-level pairing records and is idempotent");
    require(std::filesystem::exists(preserved) && std::filesystem::exists(childRecord),
            "forget preserves unrelated files and does not recurse");
    require(!Store(relative / L"notes.txt" / L"Peers").forget_all(),
            "an invalid intermediate component must not report a successful reset");
    require(std::filesystem::remove(childRecord) && std::filesystem::remove(childDirectory)
            && std::filesystem::remove(preserved) && std::filesystem::remove(directory),
            "disposable fixture files cleaned up");
    require(store.forget_all(), "an already absent pairing directory is forgotten");
}

void cng_authenticator_tests() {
    test_peer_store();
    bool approvalReached = false;
    superconnect::CngReceiverAuthenticator productAuthenticator(
        "22222222-2222-4222-8222-222222222222",
        [&](std::string_view, std::string_view) {
            approvalReached = true;
            return true;
        });
    require(productAuthenticator.load_credential("left|right")
                == superconnect::ReceiverAuthenticator::CredentialState::unavailable,
            "active Windows authenticator rejects invalid Rust PeerId");
    require(!approvalReached, "invalid identity never reaches Windows approval UI");
}
#endif

}  // namespace

int main() {
    frame_codec_tests();
    receiver_session_handshake_timer_tests();
    input_codec_tests();
    received_video_access_unit_tests();
    control_json_tests();
#ifdef SUPERCONNECT_HAS_RUST_AUTH_V1
    rust_auth_v1_known_answer_tests();
#endif
#if defined(_WIN32) && defined(SUPERCONNECT_HAS_RUST_AUTH_V1)
    cng_authenticator_tests();
#endif
    std::cout << "Superconnect Windows portable core tests passed\n";
    return 0;
}
