#include "commercial/commercial_grant.hpp"
#include "win/windows_commercial_access.hpp"
#include "win/windows_commercial_runtime.hpp"

#include <algorithm>
#include <array>
#include <atomic>
#include <chrono>
#include <condition_variable>
#include <cstdlib>
#include <cstring>
#include <iostream>
#include <mutex>
#include <string>
#include <string_view>
#include <utility>
#include <vector>

namespace {

void require(bool condition) {
    if (!condition) std::abort();
}

void wipe_text(std::string& value) noexcept {
    auto* bytes = reinterpret_cast<volatile unsigned char*>(value.data());
    for (std::size_t index = 0; index < value.size(); ++index) bytes[index] = 0;
    value.clear();
}

std::vector<std::uint8_t> hex(std::string_view value) {
    std::vector<std::uint8_t> output;
    for (std::size_t index = 0; index + 1 < value.size(); index += 2) {
        output.push_back(static_cast<std::uint8_t>(std::stoul(
            std::string(value.substr(index, 2)), nullptr, 16)));
    }
    return output;
}

struct FakeSDKState final {
    std::mutex mutex;
    std::condition_variable ready;
    std::vector<std::string> outcomes;
    std::vector<std::uint32_t> commands;
    std::string configuration;
    std::string proofAudience;
    std::vector<std::uint8_t> proofPublicKey;
    unsigned creates = 0;
    unsigned performs = 0;
    unsigned proofMessages = 0;
    unsigned proofsAccepted = 0;
    unsigned destroys = 0;
    unsigned notifications = 0;
    std::uint32_t abiVersion = 1;
    bool abiReleased = true;
};

FakeSDKState* gFakeSDK = nullptr;

}  // namespace

struct ScCommercialClientV1 {
    FakeSDKState* state = nullptr;
};

namespace {

std::uint32_t fake_abi_version() {
    if (!gFakeSDK) return 0;
    std::unique_lock lock(gFakeSDK->mutex);
    gFakeSDK->ready.wait(lock, [] { return gFakeSDK->abiReleased; });
    return gFakeSDK->abiVersion;
}

std::int32_t fake_create(
    const std::uint8_t* config,
    std::size_t length,
    ScCommercialClientV1** output
) {
    if (!gFakeSDK || !config || length == 0 || !output) return SC_COMMERCIAL_INVALID_ARGUMENT;
    auto* client = new ScCommercialClientV1{gFakeSDK};
    {
        std::scoped_lock lock(gFakeSDK->mutex);
        gFakeSDK->configuration.assign(reinterpret_cast<const char*>(config), length);
        ++gFakeSDK->creates;
    }
    *output = client;
    gFakeSDK->ready.notify_all();
    return SC_COMMERCIAL_OK;
}

std::int32_t fake_perform(
    ScCommercialClientV1* client,
    std::uint32_t command,
    ScCommercialBytesV1* output
) {
    if (!client || !output) return SC_COMMERCIAL_INVALID_ARGUMENT;
    std::string value;
    {
        std::scoped_lock lock(client->state->mutex);
        client->state->commands.push_back(command);
        const auto index = client->state->performs++;
        if (index >= client->state->outcomes.size()) return SC_COMMERCIAL_PROTOCOL_ERROR;
        value = client->state->outcomes[index];
    }
    auto* bytes = static_cast<std::uint8_t*>(std::malloc(value.size()));
    if (!bytes) return SC_COMMERCIAL_INTERNAL_ERROR;
    std::memcpy(bytes, value.data(), value.size());
    *output = {bytes, value.size(), value.size()};
    client->state->ready.notify_all();
    return SC_COMMERCIAL_OK;
}

std::int32_t fake_accept_proof(
    ScCommercialClientV1* client,
    const char*, std::size_t,
    const char*, std::size_t,
    const char*, std::size_t
) {
    if (!client) return SC_COMMERCIAL_INVALID_ARGUMENT;
    {
        std::scoped_lock lock(client->state->mutex);
        ++client->state->proofsAccepted;
    }
    client->state->ready.notify_all();
    return SC_COMMERCIAL_OK;
}

std::int32_t fake_proof_message(
    const char*, std::size_t,
    const char* audience, std::size_t audienceLength,
    const std::uint8_t* publicKey, std::size_t publicKeyLength,
    ScCommercialBytesV1* output
) {
    if (!gFakeSDK || !audience || !publicKey || !output) return SC_COMMERCIAL_INVALID_ARGUMENT;
    constexpr std::array<std::uint8_t, 4> message{1, 3, 3, 7};
    auto* bytes = static_cast<std::uint8_t*>(std::malloc(message.size()));
    if (!bytes) return SC_COMMERCIAL_INTERNAL_ERROR;
    std::memcpy(bytes, message.data(), message.size());
    {
        std::scoped_lock lock(gFakeSDK->mutex);
        gFakeSDK->proofAudience.assign(audience, audienceLength);
        gFakeSDK->proofPublicKey.assign(publicKey, publicKey + publicKeyLength);
        ++gFakeSDK->proofMessages;
    }
    *output = {bytes, message.size(), message.size()};
    gFakeSDK->ready.notify_all();
    return SC_COMMERCIAL_OK;
}

void fake_free(ScCommercialBytesV1* bytes) {
    if (!bytes) return;
    std::free(bytes->data);
    *bytes = {};
}

void fake_destroy(ScCommercialClientV1* client) {
    if (!client) return;
    {
        std::scoped_lock lock(client->state->mutex);
        ++client->state->destroys;
    }
    client->state->ready.notify_all();
    delete client;
}

superconnect::WindowsCommercialRuntimeSDK fake_sdk() {
    return {
        fake_abi_version,
        fake_create,
        fake_perform,
        fake_accept_proof,
        fake_proof_message,
        fake_free,
        fake_destroy,
    };
}

superconnect::WindowsCommercialRuntimeConfiguration configuration() {
    return {
        "https://commercial.example.test",
        "superconnect",
        "superconnect.windows.direct",
        "sandbox",
        "commercial-sdk-c",
        "1.1.0",
        "windows",
        {"https://commercial.example.test"},
    };
}

superconnect::WindowsCommercialRuntimeTrust trust() {
    auto key = std::vector<std::uint8_t>(65, 2);
    key[0] = 0x04;
    return {
        "sandbox",
        "https://issuer.example.test",
        "test-key-1",
        "com.superconnect.windows",
        std::move(key),
    };
}

superconnect::WindowsCommercialRuntimeHost host(
    unsigned& signedMessages,
    unsigned& acceptedGrants,
    unsigned& locks
) {
    superconnect::WindowsCommercialRuntimeHost result;
    result.loadDevice = [] {
        superconnect::WindowsCommercialRuntimeDevice device;
        device.installationId = std::string(43, 'I');
        device.publicKeySEC1.assign(65, 2);
        device.publicKeySEC1[0] = 0x04;
        device.thumbprint.fill(0x44);
        device.thumbprintBase64url = std::string(43, 'R');
        return std::optional(std::move(device));
    };
    result.configureAccess = [](const std::array<std::uint8_t, 32>& value) {
        return value.front() == 0x44;
    };
    result.restoreGrant = [] { return false; };
    result.signMessage = [&signedMessages](std::span<const std::uint8_t> message) {
        ++signedMessages;
        constexpr std::array<std::uint8_t, 4> expected{1, 3, 3, 7};
        require(message.size() == expected.size()
                && std::equal(message.begin(), message.end(), expected.begin()));
        return std::optional(std::vector<std::uint8_t>{0x30, 0x02, 0x01, 0x01});
    };
    result.acceptGrant = [&acceptedGrants](std::span<const std::uint8_t>, std::uint64_t, bool) {
        ++acceptedGrants;
        return false;
    };
    result.lockAccess = [&locks] { ++locks; };
    result.revokeAccess = [&locks] { ++locks; };
    result.now = [] { return 2'300'000'000ULL; };
    return result;
}

std::string locked_access() {
    return R"("access":{"applicationId":"superconnect","clientTargetId":"superconnect.windows.direct","status":"locked","capabilities":[],"issuedAt":2300000000,"validUntil":null,"offlineUntil":null,"entitlementVersion":0,"policyRevision":0,"safeReasonCode":"purchase_required","deviceId":null,"licenseEnvelope":null})";
}

std::string outcome(std::string_view state, std::string_view action, unsigned version) {
    return std::string("{\"contract\":\"COMMERCIAL-SDK-C-OUTCOME-v1\",\"runtimeSessionId\":\"rts_windows_1\",\"sessionVersion\":")
        + std::to_string(version) + ",\"state\":\"" + std::string(state) + "\"," + locked_access()
        + ",\"nextAction\":" + std::string(action) + "}";
}

std::string revoked_outcome(std::string_view reason, unsigned version) {
    return std::string("{\"contract\":\"COMMERCIAL-SDK-C-OUTCOME-v1\",\"runtimeSessionId\":\"rts_windows_1\",\"sessionVersion\":")
        + std::to_string(version)
        + ",\"state\":\"revoked\",\"access\":{\"applicationId\":\"superconnect\","
          "\"clientTargetId\":\"superconnect.windows.direct\",\"status\":\"revoked\","
          "\"capabilities\":[],\"issuedAt\":2300000000,\"validUntil\":null,"
          "\"offlineUntil\":null,\"entitlementVersion\":0,\"policyRevision\":0,"
          "\"safeReasonCode\":\""
        + std::string(reason)
        + "\",\"deviceId\":null,\"licenseEnvelope\":null},"
          "\"nextAction\":{\"type\":\"complete\"}}";
}

bool wait_for(FakeSDKState& state, unsigned calls, unsigned notifications) {
    std::unique_lock lock(state.mutex);
    return state.ready.wait_for(lock, std::chrono::seconds(2), [&] {
        return state.performs >= calls && state.notifications >= notifications;
    });
}

void strict_configuration_and_outcome_contracts() {
    const auto production = superconnect::parse_windows_commercial_runtime_configuration(
        R"({"contract":"COMMERCIAL-SDK-C-v1","serviceOrigin":"https://commercial.geminihe.org","applicationId":"superconnect","clientTargetId":"superconnect.windows.direct","environment":"production","sdk":{"name":"commercial-sdk-c","version":"1.0.0","platform":"windows"},"trustedHostedFlowOrigins":["https://commercial.geminihe.org"]})"
    );
    const auto sandbox = superconnect::parse_windows_commercial_runtime_configuration(
        R"({"contract":"COMMERCIAL-SDK-C-v1","serviceOrigin":"https://sandbox.example.test","applicationId":"superconnect","clientTargetId":"superconnect.windows.direct","environment":"sandbox","sdk":{"name":"commercial-sdk-c","version":"1.1.0","platform":"windows"},"trustedHostedFlowOrigins":["https://sandbox.example.test"]})"
    );
    const auto productionTrust = superconnect::parse_windows_commercial_runtime_trust(
        R"({"contract":"superconnect.windows-commercial-runtime-trust.v1","environment":"production","issuer":"https://commercial.geminihe.org","keyId":"commercial-superconnect-production-1","audience":"com.superconnect.windows","verificationKeySEC1Base64URL":"BMDUeXxJRgRWAnLKAh348RX-HjozXhc4mALIspf0IkbUMdhGdaK__N4FoxJTekGivL2Ga1ssC4mSZf9FnnwN_WI"})"
    );
    const auto sandboxTrust = superconnect::parse_windows_commercial_runtime_trust(
        R"({"contract":"superconnect.windows-commercial-runtime-trust.v1","environment":"sandbox","issuer":"https://issuer.example.test","keyId":"sandbox-key-1","audience":"com.superconnect.windows","verificationKeySEC1Base64URL":"BMDUeXxJRgRWAnLKAh348RX-HjozXhc4mALIspf0IkbUMdhGdaK__N4FoxJTekGivL2Ga1ssC4mSZf9FnnwN_WI"})"
    );
    require(production && sandbox && productionTrust && sandboxTrust);
    const auto productionSDK = production->sdk_json(std::string(43, 'I'), std::string(43, 'R'));
    const auto sandboxSDK = sandbox->sdk_json(std::string(43, 'I'), std::string(43, 'R'));
    require(production->sdkVersion == "1.0.0" && sandbox->sdkVersion == "1.1.0"
            && productionSDK && sandboxSDK
            && productionSDK->find("\"version\":\"1.0.0\"") != std::string::npos
            && sandboxSDK->find("\"version\":\"1.1.0\"") != std::string::npos);
    require(!superconnect::parse_windows_commercial_runtime_configuration(
        R"({"contract":"COMMERCIAL-SDK-C-v1","serviceOrigin":"https://sandbox.example.test","applicationId":"superconnect","clientTargetId":"superconnect.windows.direct","environment":"sandbox","sdk":{"name":"commercial-sdk-c","version":"1.0.1","platform":"windows"},"trustedHostedFlowOrigins":["https://sandbox.example.test"]})"
    ));
    require(!superconnect::parse_windows_commercial_runtime_configuration(
        R"({"contract":"COMMERCIAL-SDK-C-v1","serviceOrigin":"https://sandbox.example.test","applicationId":"superconnect","clientTargetId":"superconnect.windows.direct","environment":"sandbox","sdk":{"name":"commercial-sdk-c","version":"1.1.0","platform":"windows"},"device":{},"trustedHostedFlowOrigins":["https://sandbox.example.test"]})"
    ));
    require(!superconnect::parse_windows_commercial_runtime_configuration(
        R"({"contract":"COMMERCIAL-SDK-C-v1","serviceOrigin":"https://sandbox.example.test\"},\"device\":null","applicationId":"superconnect","clientTargetId":"superconnect.windows.direct","environment":"sandbox","sdk":{"name":"commercial-sdk-c","version":"1.1.0","platform":"windows"},"trustedHostedFlowOrigins":["https://sandbox.example.test"]})"
    ));
    const auto parsed = superconnect::parse_windows_commercial_runtime_outcome(outcome(
        "requires_hosted_flow",
        R"({"type":"open_hosted_url","url":"https://commercial.example.test/flow/1","expiresAt":2300000300})",
        1));
    require(parsed && parsed->action == superconnect::WindowsCommercialRuntimeAction::openHostedUrl);
}

void hosted_and_device_callbacks_never_authorize() {
    unsigned signedMessages = 0;
    unsigned acceptedGrants = 0;
    unsigned locks = 0;
    std::vector<std::int32_t> observedStatuses;
    FakeSDKState state;
    state.outcomes = {
        outcome("requires_hosted_flow",
            R"({"type":"open_hosted_url","url":"https://commercial.example.test/flow/1","expiresAt":2300000300})", 1),
        outcome("requires_hosted_flow", R"({"type":"wait"})", 2),
    };
    gFakeSDK = &state;
    {
        auto runtimeHost = host(signedMessages, acceptedGrants, locks);
        runtimeHost.sdkStatusObserved = [&observedStatuses](std::int32_t status) {
            observedStatuses.push_back(status);
        };
        superconnect::WindowsCommercialRuntime runtime(
            configuration(), trust(), fake_sdk(), std::move(runtimeHost));
        runtime.set_state_changed([&state] {
            {
                std::scoped_lock lock(state.mutex);
                ++state.notifications;
            }
            state.ready.notify_all();
        });
        require(runtime.request(superconnect::WindowsCommercialRuntimeCommand::ensureAccess));
        require(wait_for(state, 1, 1));
        const auto url = runtime.take_hosted_url();
        require(url && *url == "https://commercial.example.test/flow/1");
        runtime.foreground_returned();
        require(wait_for(state, 2, 2));
        runtime.shutdown();
    }
    require(state.creates == 1 && state.destroys == 1 && acceptedGrants == 0);
    require(observedStatuses == std::vector<std::int32_t>{
        SC_COMMERCIAL_OK, SC_COMMERCIAL_OK});
    require(state.configuration.find("\"sdk\":{\"name\":\"commercial-sdk-c\",\"version\":\"1.1.0\"")
                != std::string::npos
            && state.configuration.find("\"device\":{\"installationId\":")
                != std::string::npos);

    FakeSDKState proofState;
    proofState.outcomes = {
        outcome("device_required",
            R"({"type":"sign_device_challenge","challengeId":"challenge_windows_1","payloadBase64url":"abc","expiresAt":2300000300})", 1),
        outcome("locked", R"({"type":"complete"})", 2),
    };
    gFakeSDK = &proofState;
    {
        superconnect::WindowsCommercialRuntime runtime(
            configuration(), trust(), fake_sdk(), host(signedMessages, acceptedGrants, locks));
        runtime.set_state_changed([&proofState] {
            {
                std::scoped_lock lock(proofState.mutex);
                ++proofState.notifications;
            }
            proofState.ready.notify_all();
        });
        require(runtime.request(superconnect::WindowsCommercialRuntimeCommand::restoreAccess));
        require(wait_for(proofState, 2, 1));
        runtime.shutdown();
    }
    require(proofState.proofMessages == 1 && proofState.proofsAccepted == 1
            && signedMessages == 1 && acceptedGrants == 0);
    require(proofState.proofAudience == "com.superconnect.windows"
            && proofState.proofPublicKey.size() == 65 && locks >= 1);
    gFakeSDK = nullptr;
}

void manage_account_product_intent_stays_locked_and_non_destructive() {
    unsigned signedMessages = 0;
    unsigned acceptedGrants = 0;
    unsigned locks = 0;
    unsigned legacyDeletionEffects = 0;
    superconnect::WindowsCommercialAccessStorage storage;
    storage.loadAccountDeletionFence = [] {
        return superconnect::WindowsAccountDeletionFenceState::absent;
    };
    storage.storeAccountDeletionFence = [&](superconnect::WindowsAccountDeletionFenceState) {
        ++legacyDeletionEffects;
        return true;
    };
    storage.clearAccountDeletionFence = [&] {
        ++legacyDeletionEffects;
        return true;
    };
    superconnect::WindowsCommercialAccess access({}, std::move(storage));
    FakeSDKState state;
    state.outcomes = {
        outcome("requires_hosted_flow",
            R"({"type":"open_hosted_url","url":"https://commercial.example.test/account/1","expiresAt":2300000300})", 1),
    };
    gFakeSDK = &state;
    const auto runtimeConfiguration = configuration();
    auto runtimeHost = host(signedMessages, acceptedGrants, locks);
    runtimeHost.configureAccess = [&access](const std::array<std::uint8_t, 32>& thumbprint) {
        auto key = std::vector<std::uint8_t>(65, 2);
        key[0] = 0x04;
        access.configure({
            std::move(key), "https://issuer.example.test",
            "com.superconnect.windows", thumbprint,
        });
        return true;
    };
    runtimeHost.lockAccess = [&] {
        ++locks;
        access.lock();
    };
    runtimeHost.revokeAccess = [&] {
        ++locks;
        access.clear_or_revoke();
    };
    {
        superconnect::WindowsCommercialRuntime runtime(
            runtimeConfiguration, trust(), fake_sdk(), std::move(runtimeHost));
        runtime.set_state_changed([&state] {
            {
                std::scoped_lock lock(state.mutex);
                ++state.notifications;
            }
            state.ready.notify_all();
        });
        require(runtime.request(superconnect::WindowsCommercialRuntimeCommand::manageAccount));
        require(wait_for(state, 1, 1));
        auto hostedUrl = runtime.take_hosted_url();
        require(hostedUrl && runtimeConfiguration.trusts(*hostedUrl));
        wipe_text(*hostedUrl);
        const auto snapshot = access.snapshot();
        require(snapshot.state == superconnect::WindowsCommercialAccessState::locked
                && !snapshot.authorized && !snapshot.accountDeletionFenced
                && !snapshot.accountDeletionCleanupPartial);
        runtime.shutdown();
    }
    require(state.commands == std::vector<std::uint32_t>{SC_COMMERCIAL_COMMAND_MANAGE_ACCOUNT});
    require(state.creates == 1 && state.destroys == 1 && acceptedGrants == 0
            && signedMessages == 0 && legacyDeletionEffects == 0);
    gFakeSDK = nullptr;
}

void independent_management_client_does_not_share_access_cursor() {
    unsigned signedMessages = 0;
    unsigned acceptedGrants = 0;
    unsigned locks = 0;
    FakeSDKState state;
    state.abiReleased = false;
    state.outcomes = {
        outcome("requires_hosted_flow",
            R"({"type":"open_hosted_url","url":"https://commercial.example.test/access/1","expiresAt":2300000300})", 1),
        outcome("requires_hosted_flow",
            R"({"type":"open_hosted_url","url":"https://commercial.example.test/account/1","expiresAt":2300000300})", 1),
    };
    gFakeSDK = &state;
    superconnect::WindowsCommercialRuntime accessRuntime(
        configuration(), trust(), fake_sdk(), host(signedMessages, acceptedGrants, locks));
    superconnect::WindowsCommercialRuntime managementRuntime(
        configuration(), trust(), fake_sdk(), host(signedMessages, acceptedGrants, locks));
    const auto notify = [&state] {
        {
            std::scoped_lock lock(state.mutex);
            ++state.notifications;
        }
        state.ready.notify_all();
    };
    accessRuntime.set_state_changed(notify);
    managementRuntime.set_state_changed(notify);
    require(accessRuntime.request(superconnect::WindowsCommercialRuntimeCommand::ensureAccess));
    require(managementRuntime.request(superconnect::WindowsCommercialRuntimeCommand::manageAccount));
    {
        std::scoped_lock lock(state.mutex);
        state.abiReleased = true;
    }
    state.ready.notify_all();
    require(wait_for(state, 2, 2));
    const auto accessUrl = accessRuntime.take_hosted_url();
    const auto managementUrl = managementRuntime.take_hosted_url();
    accessRuntime.shutdown();
    managementRuntime.shutdown();
    auto commands = state.commands;
    std::sort(commands.begin(), commands.end());
    require(accessUrl && managementUrl && state.creates == 2 && state.destroys == 2);
    require(commands == std::vector<std::uint32_t>{
        SC_COMMERCIAL_COMMAND_ENSURE_ACCESS, SC_COMMERCIAL_COMMAND_MANAGE_ACCOUNT});
    gFakeSDK = nullptr;
}

void shared_device_owner_loads_one_identity_for_both_clients() {
    std::atomic<unsigned> loadCalls{0};
    std::mutex gateMutex;
    std::condition_variable gate;
    bool loadEntered = false;
    bool managementStarted = false;
    bool releaseLoad = false;
    superconnect::WindowsCommercialRuntimeDevice fixture;
    fixture.installationId = std::string(43, 'I');
    fixture.publicKeySEC1.assign(65, 2);
    fixture.publicKeySEC1.front() = 0x04;
    fixture.thumbprint.fill(0x44);
    fixture.thumbprintBase64url = std::string(43, 'R');
    superconnect::WindowsCommercialRuntimeDeviceOwner owner([&] {
        ++loadCalls;
        std::unique_lock lock(gateMutex);
        loadEntered = true;
        gate.notify_all();
        gate.wait(lock, [&] { return releaseLoad; });
        return std::optional(fixture);
    });
    std::optional<superconnect::WindowsCommercialRuntimeDevice> accessIdentity;
    std::optional<superconnect::WindowsCommercialRuntimeDevice> managementIdentity;
    std::jthread accessClient([&] { accessIdentity = owner.load(); });
    {
        std::unique_lock lock(gateMutex);
        gate.wait(lock, [&] { return loadEntered; });
    }
    std::jthread managementClient([&] {
        {
            std::scoped_lock lock(gateMutex);
            managementStarted = true;
        }
        gate.notify_all();
        managementIdentity = owner.load();
    });
    {
        std::unique_lock lock(gateMutex);
        gate.wait(lock, [&] { return managementStarted; });
        releaseLoad = true;
    }
    gate.notify_all();
    accessClient.join();
    managementClient.join();
    require(loadCalls == 1 && accessIdentity && managementIdentity);
    require(accessIdentity->installationId == managementIdentity->installationId
            && accessIdentity->thumbprint == managementIdentity->thumbprint
            && accessIdentity->publicKeySEC1 == managementIdentity->publicKeySEC1);

    std::atomic<unsigned> failedCalls{0};
    superconnect::WindowsCommercialRuntimeDeviceOwner failedOwner([&] {
        ++failedCalls;
        return std::optional<superconnect::WindowsCommercialRuntimeDevice>{};
    });
    std::optional<superconnect::WindowsCommercialRuntimeDevice> firstFailure;
    std::optional<superconnect::WindowsCommercialRuntimeDevice> secondFailure;
    std::jthread firstClient([&] { firstFailure = failedOwner.load(); });
    std::jthread secondClient([&] { secondFailure = failedOwner.load(); });
    firstClient.join();
    secondClient.join();
    require(failedCalls == 1 && !firstFailure && !secondFailure);
}

void account_deleted_completion_is_exactly_scoped() {
    unsigned signedMessages = 0;
    unsigned acceptedGrants = 0;
    unsigned locks = 0;
    unsigned accountDeleted = 0;
    unsigned ordinaryRevokes = 0;
    FakeSDKState deletionState;
    deletionState.outcomes = {revoked_outcome("account_deleted", 1)};
    gFakeSDK = &deletionState;
    {
        auto runtimeHost = host(signedMessages, acceptedGrants, locks);
        runtimeHost.accountDeleted = [&] { ++accountDeleted; };
        runtimeHost.revokeAccess = [&] { ++ordinaryRevokes; };
        superconnect::WindowsCommercialRuntime runtime(
            configuration(), trust(), fake_sdk(), std::move(runtimeHost));
        runtime.set_state_changed([&deletionState] {
            {
                std::scoped_lock lock(deletionState.mutex);
                ++deletionState.notifications;
            }
            deletionState.ready.notify_all();
        });
        require(runtime.request(superconnect::WindowsCommercialRuntimeCommand::manageAccount));
        require(wait_for(deletionState, 1, 1));
        require(!runtime.can_request());
        runtime.shutdown();
    }
    require(accountDeleted == 1 && ordinaryRevokes == 0 && acceptedGrants == 0);

    FakeSDKState revokedState;
    revokedState.outcomes = {revoked_outcome("access_revoked", 1)};
    gFakeSDK = &revokedState;
    {
        auto runtimeHost = host(signedMessages, acceptedGrants, locks);
        runtimeHost.accountDeleted = [&] { ++accountDeleted; };
        runtimeHost.revokeAccess = [&] { ++ordinaryRevokes; };
        superconnect::WindowsCommercialRuntime runtime(
            configuration(), trust(), fake_sdk(), std::move(runtimeHost));
        runtime.set_state_changed([&revokedState] {
            {
                std::scoped_lock lock(revokedState.mutex);
                ++revokedState.notifications;
            }
            revokedState.ready.notify_all();
        });
        require(runtime.request(superconnect::WindowsCommercialRuntimeCommand::ensureAccess));
        require(wait_for(revokedState, 1, 1));
        runtime.shutdown();
    }
    require(accountDeleted == 1 && ordinaryRevokes == 1 && acceptedGrants == 0);
    gFakeSDK = nullptr;
}

void initialization_failure_disables_runtime_actions() {
    unsigned signedMessages = 0;
    unsigned acceptedGrants = 0;
    unsigned locks = 0;
    FakeSDKState state;
    state.abiVersion = 0;
    state.abiReleased = false;
    gFakeSDK = &state;
    superconnect::WindowsCommercialRuntime runtime(
        configuration(), trust(), fake_sdk(), host(signedMessages, acceptedGrants, locks));
    runtime.set_state_changed([&state] {
        {
            std::scoped_lock lock(state.mutex);
            ++state.notifications;
        }
        state.ready.notify_all();
    });
    {
        std::scoped_lock lock(state.mutex);
        state.abiReleased = true;
    }
    state.ready.notify_all();
    require(wait_for(state, 0, 1));
    require(!runtime.can_request()
            && !runtime.request(superconnect::WindowsCommercialRuntimeCommand::ensureAccess));
    runtime.shutdown();
    gFakeSDK = nullptr;
}

void existing_signed_vector_remains_the_only_host_grant_evidence() {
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
        "2ff40dd96a3653e6e45445d32dfe486eced75c7a90c6a18881c0a3");
    std::array<std::uint8_t, 32> device{};
    device.fill(0x44);
    const std::vector<std::uint8_t> tokenBytes(token.begin(), token.end());
    require(superconnect::windows_commercial_runtime_token_has_key_id(token, "test-key-1"));
    require(superconnect::verify_commercial_grant(
        tokenBytes, publicKey, "https://license.superconnect.example", "com.superconnect.mac",
        device, 2'000'000'000, 2'000'000'000).has_value());
    // This existing signed vector proves only the local host verifier, never provider payment.
}

void native_device_identity_and_der_signature() {
#ifdef _WIN32
    const auto first = superconnect::windows_platform_commercial_runtime_device();
    const auto second = superconnect::windows_platform_commercial_runtime_device();
    require(first && second && first->installationId == second->installationId
            && first->publicKeySEC1 == second->publicKeySEC1);
    const std::array<std::uint8_t, 4> message{1, 3, 3, 7};
    const auto signature = superconnect::windows_platform_sign_commercial_runtime_message(message);
    require(signature && !signature->empty() && signature->front() == 0x30);
#endif
}

void live_runtime_smoke_if_requested() {
    const char* enabled = std::getenv("SC_WINDOWS_COMMERCIAL_RUNTIME_LIVE_SMOKE");
    if (!enabled || std::strcmp(enabled, "1") != 0) return;
    struct Observation final {
        std::mutex mutex;
        std::condition_variable ready;
        std::vector<std::int32_t> statuses;
        unsigned completions = 0;
    } observation;
    bool selectedReady = false;
    bool sdkReady = false;
    bool requestAccepted = false;
    bool hostedUrlPresent = false;
    bool hostedUrlTrusted = false;
    bool accessLocked = false;
    bool foregroundScheduled = false;
    std::size_t secondCallCount = 0;
    auto fail = [&](std::string_view label) {
        std::vector<std::int32_t> statuses;
        unsigned completions = 0;
        {
            std::scoped_lock lock(observation.mutex);
            statuses = observation.statuses;
            completions = observation.completions;
        }
        std::cerr << "LIVE_SMOKE_FAIL label=" << label
                  << " selected=" << selectedReady
                  << " sdk=" << sdkReady
                  << " request=" << requestAccepted
                  << " statuses=[";
        for (std::size_t index = 0; index < statuses.size(); ++index) {
            if (index != 0) std::cerr << ',';
            std::cerr << statuses[index];
        }
        std::cerr << "] completions=" << completions
                  << " hostedUrlPresent=" << hostedUrlPresent
                  << " hostedUrlTrusted=" << hostedUrlTrusted
                  << " accessLocked=" << accessLocked
                  << " foregroundScheduled=" << foregroundScheduled
                  << " secondCallCount=" << secondCallCount << '\n';
        std::cerr.flush();
        std::abort();
    };

    const auto selected = superconnect::windows_load_commercial_runtime_configuration();
    selectedReady = selected.selection
            == superconnect::WindowsCommercialRuntimeSelection::configured
        && selected.configuration && selected.trust;
    if (!selectedReady) fail("selection");
    const auto sdk = superconnect::windows_linked_commercial_runtime_sdk();
    sdkReady = sdk.available();
    if (!sdkReady) fail("sdk");

    auto runtimeHost = superconnect::make_windows_commercial_runtime_host(*selected.trust);
    runtimeHost.sdkStatusObserved = [&observation](std::int32_t status) {
        {
            std::scoped_lock lock(observation.mutex);
            observation.statuses.push_back(status);
        }
        observation.ready.notify_all();
    };
    superconnect::WindowsCommercialRuntime runtime(
        *selected.configuration, *selected.trust, sdk, std::move(runtimeHost));
    runtime.set_state_changed([&observation] {
        {
            std::scoped_lock lock(observation.mutex);
            ++observation.completions;
        }
        observation.ready.notify_all();
    });
    auto waitFor = [&observation](unsigned completions, std::size_t calls) {
        std::unique_lock lock(observation.mutex);
        return observation.ready.wait_for(lock, std::chrono::seconds(45), [&] {
            return observation.completions >= completions
                && observation.statuses.size() >= calls;
        });
    };

    requestAccepted = runtime.request(superconnect::WindowsCommercialRuntimeCommand::ensureAccess);
    if (!requestAccepted) fail("request");
    if (!waitFor(1, 1)) fail("first_completion");
    auto hostedUrl = runtime.take_hosted_url();
    hostedUrlPresent = hostedUrl.has_value() && !hostedUrl->empty();
    hostedUrlTrusted = hostedUrlPresent && selected.configuration->trusts(*hostedUrl);
    if (hostedUrl) wipe_text(*hostedUrl);
    std::size_t firstCallCount = 0;
    bool firstStatusesOK = false;
    {
        std::scoped_lock lock(observation.mutex);
        firstCallCount = observation.statuses.size();
        firstStatusesOK = std::all_of(
            observation.statuses.begin(), observation.statuses.end(),
            [](std::int32_t status) { return status == SC_COMMERCIAL_OK; });
    }
    accessLocked =
        superconnect::windows_commercial_access().state()
        == superconnect::WindowsCommercialAccessState::locked;
    if (!firstStatusesOK) fail("first_status");
    if (!hostedUrlPresent || !hostedUrlTrusted) fail("hosted_action");
    if (!accessLocked) fail("first_access");
    foregroundScheduled = runtime.can_request();
    runtime.foreground_returned();
    if (!foregroundScheduled) fail("foreground_schedule");
    if (!waitFor(2, firstCallCount + 1)) fail("second_completion");
    std::size_t completedCalls = 0;
    bool allStatusesOK = false;
    {
        std::scoped_lock lock(observation.mutex);
        allStatusesOK = std::all_of(
            observation.statuses.begin(), observation.statuses.end(),
            [](std::int32_t status) { return status == SC_COMMERCIAL_OK; });
        completedCalls = observation.statuses.size();
    }
    secondCallCount = completedCalls - firstCallCount;
    accessLocked = superconnect::windows_commercial_access().state()
        == superconnect::WindowsCommercialAccessState::locked;
    if (!allStatusesOK) fail("second_status");
    if (secondCallCount == 0) fail("second_call");
    if (!accessLocked) fail("second_access");
    auto repeatedHostedUrl = runtime.take_hosted_url();
    if (repeatedHostedUrl) wipe_text(*repeatedHostedUrl);
    runtime.shutdown();
    std::cout << "PASS: commercial runtime live smoke hosted=1 accessLocked=1\n";
}

}  // namespace

int main() {
    strict_configuration_and_outcome_contracts();
    hosted_and_device_callbacks_never_authorize();
    manage_account_product_intent_stays_locked_and_non_destructive();
    independent_management_client_does_not_share_access_cursor();
    shared_device_owner_loads_one_identity_for_both_clients();
    account_deleted_completion_is_exactly_scoped();
    initialization_failure_disables_runtime_actions();
    existing_signed_vector_remains_the_only_host_grant_evidence();
    native_device_identity_and_der_signature();
    live_runtime_smoke_if_requested();
    return 0;
}
