#include "win/windows_receiver_server.hpp"
#include "core/source_session.hpp"
#include "core/rust_auth_v1.hpp"
#include <ws2tcpip.h>
#include <algorithm>
#include <array>
#include <chrono>
#include <condition_variable>
#include <cstdlib>
#include <deque>
#include <future>
#include <iostream>
#include <mutex>
#include <thread>

namespace {
using namespace superconnect;

void require(bool condition, std::string_view message) {
    if (!condition) {
        std::cerr << "FAIL: " << message << '\n';
        std::exit(1);
    }
}

template<std::size_t Size>
std::array<std::uint8_t, Size> filled(std::uint8_t value) {
    std::array<std::uint8_t, Size> output{};
    output.fill(value);
    return output;
}

class FakeSourceAuthenticator final : public SourceAuthenticator {
public:
    std::optional<std::array<std::uint8_t, 65>> local_enrollment_public_key() override {
        return filled<65>(7);
    }

    CredentialState load_credential(std::string_view peerId) override {
        loadedPeer = peerId;
        return peerId == "receiver" ? CredentialState::present : CredentialState::unavailable;
    }

    bool open_enrollment(
        std::string_view,
        std::span<const std::uint8_t>,
        std::span<const std::uint8_t>,
        std::span<const std::uint8_t>,
        std::span<const std::uint8_t>
    ) override {
        return false;
    }

    std::optional<AuthProof> create_auth_proof(
        std::string_view peerId,
        std::span<const std::uint8_t> responderChallenge
    ) override {
        if (peerId != "receiver" || responderChallenge.size() != 32) return std::nullopt;
        auto proof = RustAuthV1::create_proof(secret, "source", peerId, responderChallenge);
        if (!proof) return std::nullopt;
        AuthProof output{.proof = proof.bytes, .localChallenge = filled<32>(2)};
        localChallenge = output.localChallenge;
        return output;
    }

    bool verify_mutual_proof(
        std::string_view peerId,
        std::span<const std::uint8_t> challenge,
        std::span<const std::uint8_t> proof
    ) override {
        return peerId == "receiver" && challenge.size() == 32 && proof.size() == 32
            && std::equal(challenge.begin(), challenge.end(), localChallenge.begin())
            && RustAuthV1::verify_proof(proof, secret, peerId, "source", challenge)
                == RustAuthV1Status::success;
    }

    std::optional<RustSecureRecordMaterial> record_material(
        std::string_view peerId
    ) override {
        if (peerId != "receiver") return std::nullopt;
        return RustSecureRecordMaterial{
            .pairSecret = secret,
            .responderChallenge = filled<32>(1),
            .initiatorChallenge = localChallenge,
        };
    }

    bool write_credential(std::string_view) override { return false; }
    void reset() noexcept override { ++resetCount; }

    std::string loadedPeer;
    std::size_t resetCount = 0;

private:
    std::array<std::uint8_t, 32> secret = filled<32>(6);
    std::array<std::uint8_t, 32> localChallenge{};
};

class FakeReceiverAuthenticator final : public ReceiverAuthenticator {
public:
    bool missing = false;
    std::function<bool()> ask;
    CredentialState load_credential(std::string_view peerId) override {
        if (missing) return CredentialState::missing;
        activePeer = peerId;
        return peerId == "source" ? CredentialState::present : CredentialState::unavailable;
    }

    bool approve_enrollment(std::string_view, std::string_view) override {
        return ask && ask();
    }

    std::optional<AuthChallenge> prepare_enrollment(
        std::string_view, std::span<const std::uint8_t>
    ) override {
        return std::nullopt;
    }

    std::optional<AuthChallenge> generate_challenge(std::string_view peerId) override {
        if (peerId != "source") return std::nullopt;
        responderChallenge = filled<32>(1);
        return AuthChallenge{.nonce = responderChallenge};
    }

    bool verify_peer(
        std::string_view peerId,
        std::span<const std::uint8_t> nonce,
        std::span<const std::uint8_t> proof
    ) override {
        verified = peerId == "source" && nonce.size() == 32 && proof.size() == 32
            && RustAuthV1::verify_proof(proof, secret, peerId, "receiver", nonce)
                == RustAuthV1Status::success;
        return verified;
    }

    std::optional<std::array<std::uint8_t, SC_AUTH_PROOF_BYTES>> create_mutual_proof(
        std::string_view peerId,
        std::span<const std::uint8_t> peerNonce
    ) override {
        if (!verified || peerId != "source" || peerNonce.size() != 32) return std::nullopt;
        initiatorChallenge.assign(peerNonce.begin(), peerNonce.end());
        const auto proof = RustAuthV1::create_proof(
            secret, "receiver", peerId, peerNonce);
        return proof ? std::optional(proof.bytes) : std::nullopt;
    }

    std::optional<RustSecureRecordMaterial> record_material(
        std::string_view peerId
    ) override {
        if (!verified || peerId != "source" || initiatorChallenge.size() != 32) {
            return std::nullopt;
        }
        RustSecureRecordMaterial output{
            .pairSecret = secret,
            .responderChallenge = responderChallenge,
            .initiatorChallenge = {},
        };
        std::copy(initiatorChallenge.begin(), initiatorChallenge.end(),
                  output.initiatorChallenge.begin());
        return output;
    }

    bool write_credential(std::string_view) override { return false; }
    void reset() noexcept override { ++resetCount; }

    std::string activePeer;
    std::size_t resetCount = 0;
    bool verified = false;

private:
    std::array<std::uint8_t, 32> secret = filled<32>(6);
    std::array<std::uint8_t, 32> responderChallenge{};
    std::vector<std::uint8_t> initiatorChallenge;
};

constexpr std::uint64_t kReceiverCapabilities =
    SC_CAPABILITY_BIT_MEDIA_RECEIVER
    | SC_CAPABILITY_BIT_PROJECTION_MIRROR
    | SC_CAPABILITY_BIT_TRANSPORT_TCP;

constexpr capability_intent_profile_v2_wire::CapabilityIntentProfileV2Axes kReceiverProfile{
    .local_role_bits = SC_COLLABORATION_INTENT_BIT_ROLE_SINK,
    .source_topology_bits = SC_COLLABORATION_INTENT_BIT_SOURCE_MIRROR,
    .sink_presentation_bits = SC_COLLABORATION_INTENT_BIT_SINK_WINDOWED,
    .input_policy_bits = SC_COLLABORATION_INTENT_BIT_INPUT_VIEW_ONLY,
    .transport_preference_bits = SC_COLLABORATION_INTENT_BIT_TRANSPORT_RELIABLE,
    .topology_bits = SC_COLLABORATION_INTENT_BIT_TOPOLOGY_DIRECT,
};


// Known non-production fixture credentials above; real Rust Auth/Record and TCP below.
struct Observed {
    std::mutex mutex;
    std::condition_variable changed;
    bool listening = false;
    unsigned admitted = 0;
    unsigned configs = 0;
    unsigned disconnected = 0;
    bool prompting = false;
    bool approved = false;
    bool rejected = false;
    void wait(const std::function<bool()>& predicate) {
        std::unique_lock lock(mutex);
        require(changed.wait_for(lock, std::chrono::seconds(5), predicate),
            "production callback reached within fixture deadline");
    }
    void event(ReceiverPresentationEvent event) {
        std::scoped_lock lock(mutex);
        if (event.fact == ReceiverPresentationFact::listenerListening) listening = true;
        if (event.fact == ReceiverPresentationFact::admissionAccepted) ++admitted;
        if (event.fact == ReceiverPresentationFact::admissionApproved) approved = true;
        if (event.fact == ReceiverPresentationFact::admissionRejected) rejected = true;
        changed.notify_all();
    }
};

SOCKET connect_peer(unsigned short port) {
    SOCKET peer = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP);
    require(peer != INVALID_SOCKET, "fixture TCP socket");
    sockaddr_in address{};
    address.sin_family = AF_INET;
    address.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    address.sin_port = htons(port);
    require(connect(peer, reinterpret_cast<sockaddr*>(&address), sizeof(address)) == 0,
        "connect actual product TCP listener");
    DWORD timeout = 2000;
    setsockopt(peer, SOL_SOCKET, SO_RCVTIMEO, reinterpret_cast<char*>(&timeout), sizeof(timeout));
    return peer;
}

unsigned short unused_port() {
    SOCKET probe = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP);
    sockaddr_in address{};
    address.sin_family = AF_INET;
    address.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    require(bind(probe, reinterpret_cast<sockaddr*>(&address), sizeof(address)) == 0, "reserve test port");
    int size = sizeof(address);
    require(getsockname(probe, reinterpret_cast<sockaddr*>(&address), &size) == 0, "read ephemeral port");
    closesocket(probe);
    return ntohs(address.sin_port);
}

void run(bool appStop, bool duringPairing) {
    WSADATA data{};
    require(WSAStartup(MAKEWORD(2, 2), &data) == 0, "fixture Winsock lifetime");
    Observed observed;
    WindowsReceiverCallbacks callbacks{};
    auto auth = std::make_shared<FakeReceiverAuthenticator>();
    WindowsPairingWindow pairing;
    auth->missing = duringPairing;
    callbacks.onPairingWindow = [&](WindowsPairingWindow gate) { pairing = std::move(gate); };
    auth->ask = [&] {
        require(pairing.valid(),"new prompt uses a live listener admission deadline");
        {
            std::scoped_lock lock(observed.mutex);
            observed.prompting = true;
            observed.changed.notify_all();
        }
        while (pairing.valid()) std::this_thread::sleep_for(std::chrono::milliseconds(5));
        return false;
    };
    callbacks.onPresentation = [&](ReceiverPresentationEvent event) { observed.event(event); };
    callbacks.onVideoConfig = [&](std::uint64_t, const VideoConfig&) {
        std::scoped_lock lock(observed.mutex);
        ++observed.configs;
        observed.changed.notify_all();
    };
    callbacks.onDisconnected = [&](std::uint64_t) {
        std::scoped_lock lock(observed.mutex);
        ++observed.disconnected;
        observed.changed.notify_all();
    };
    WindowsReceiverServer server("receiver", "Stop fixture", ReceiverCaps{1920, 1080, 60, 1.F},
        kReceiverCapabilities, kReceiverProfile, std::move(callbacks),
        auth, [] { return true; });
    const auto port = unused_port();
    require(server.start(port), "real server starts with fixture-injected listener gate");
    observed.wait([&] { return observed.listening; });
    SOCKET peer = connect_peer(port);
    observed.wait([&] { return observed.admitted == 1; });
    if (!appStop) {
        require(!server.ready_generation(), "accepted peer is genuinely pre-Ready");
        server.stop_current_peer();
        char byte{};
        const int received = recv(peer, &byte, 1, 0);
        std::cout << "preReady recv=" << received << " error="
                  << (received == SOCKET_ERROR ? WSAGetLastError() : 0) << std::endl;
        require(received == 0, "Stop cancels accepted pre-Ready owner without unauthenticated BYE");
        closesocket(peer);
        peer = connect_peer(port);
        observed.wait([&] { return observed.admitted == 2; });
    }

    std::uint64_t operation = 0;
    std::deque<SourceSessionCallbacks::WriteCompletion> completions;
    SourceSessionCallbacks sourceCallbacks{};
    sourceCallbacks.openTransport = [&](std::uint64_t value) { operation = value; return true; };
    sourceCallbacks.write = [&](std::vector<std::uint8_t> bytes,
                                SourceSessionCallbacks::WriteCompletion completion) {
        std::size_t offset = 0;
        while (offset < bytes.size()) {
            const int sent = send(peer, reinterpret_cast<const char*>(bytes.data() + offset),
                static_cast<int>(bytes.size() - offset), 0);
            if (sent <= 0) return false;
            offset += sent;
        }
        completions.push_back(std::move(completion));
        return true;
    };
    sourceCallbacks.armHandshakeTimer = [](std::uint64_t) { return true; };
    sourceCallbacks.cancelHandshakeTimer = [](std::uint64_t) {};
    sourceCallbacks.onCapabilityBinding = [](const SourceCapabilityBinding&) { return true; };
    SourceSession source("source", "Stop source fixture", SourceVideoConfig{},
        std::make_shared<FakeSourceAuthenticator>(), std::move(sourceCallbacks), 1);
    auto settle = [&] {
        while (!completions.empty()) {
            auto completion = std::move(completions.front());
            completions.pop_front();
            if (completion) completion(true);
        }
    };
    source.start();
    source.transport_opened(operation);
    settle();
    if (duringPairing) {
        observed.wait([&] { return observed.prompting; });
        const auto started = std::chrono::steady_clock::now();
        if (appStop) server.stop();
        else server.stop_current_peer();
        observed.wait([&] { return observed.rejected; });
        require(std::chrono::steady_clock::now() - started < std::chrono::seconds(2),
                "an outstanding prompt cannot block stop");
        require(!server.ready_generation() && !observed.approved && observed.configs == 0,
                "cancelled enrollment never grants admission or sends video");
        closesocket(peer);
        if (!appStop) {
            peer = connect_peer(port);
            observed.wait([&] { return observed.admitted == 3; });
            server.stop_current_peer();
            closesocket(peer);
        }
        server.stop();
        WSACleanup();
        return;
    }
    std::array<std::uint8_t, 65536> bytes{};
    while (source.state() != SourceSessionState::ready) {
        const int size = recv(peer, reinterpret_cast<char*>(bytes.data()), static_cast<int>(bytes.size()), 0);
        require(size > 0, "real mutual authentication and Record negotiation receive");
        source.ingest(std::span(bytes.data(), static_cast<std::size_t>(size)));
        settle();
        require(source.state() != SourceSessionState::failed, "mutual handshake accepted");
    }
    observed.wait([&] { return observed.configs == 1; });
    require(server.ready_generation().has_value() && source.records_active(), "both owners Ready with Record");
    // Enter the production idle recv (1000ms). This delay belongs only to the RED fixture.
    std::this_thread::sleep_for(std::chrono::milliseconds(100));
    auto stopped = std::async(std::launch::async, [&] {
        if (appStop) server.stop();
        else server.stop_current_peer();
    });
    unsigned receivedBytes = 0;
    for (;;) {
        const int size = recv(peer, reinterpret_cast<char*>(bytes.data()), static_cast<int>(bytes.size()), 0);
        require(size >= 0, "normal Stop delivers orderly TCP close, not timeout/reset");
        if (!size) break;
        receivedBytes += static_cast<unsigned>(size);
        source.ingest(std::span(bytes.data(), static_cast<std::size_t>(size)));
        settle();
    }
    // Do not call transport_closed: only the decoded authenticated BYE can close this source here.
    std::cout << "authenticated bytes=" << receivedBytes << " sourceClosed="
              << (source.state() == SourceSessionState::closed) << std::endl;
    require(receivedBytes > 0 && source.state() == SourceSessionState::closed,
        "normal Stop writes authenticated BYE before TCP close");
    stopped.get();
    observed.wait([&] { return observed.disconnected == 1; });
    require(!server.ready_generation() && !server.connected(), "closed owner is not retained");
    closesocket(peer);
    server.stop();
    WSACleanup();
}
} // namespace

int main(int argc, char** argv) {
    const bool appStop = argc > 1 && std::string_view(argv[1]) == "app";
    run(appStop, true);
    run(appStop, false);
    std::cout << "PASS: real TCP explicit Stop and owner retirement\n";
}
