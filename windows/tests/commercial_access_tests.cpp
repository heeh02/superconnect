#include "commercial/email_activation.hpp"
#include "win/windows_commercial_access.hpp"
#include "win/windows_commercial_composition.hpp"
#include "win/windows_commercial_fence.hpp"

#include <array>
#include <condition_variable>
#include <cstdint>
#include <cstdlib>
#include <iostream>
#include <mutex>
#include <optional>
#include <span>
#include <string>
#include <string_view>
#include <thread>
#include <utility>
#include <vector>

namespace {

using superconnect::ActivationOperation;
using superconnect::EmailActivationClient;
using superconnect::EmailActivationResponse;
using superconnect::EmailActivationState;
using superconnect::WindowsCommercialAccess;
using superconnect::WindowsCommercialAccessConfig;
using superconnect::WindowsCommercialAccessStorage;
using superconnect::WindowsAccountDeletionFenceState;
using superconnect::WindowsCommercialFenceOwner;
using superconnect::WindowsListenerFence;

void require(bool condition, std::string_view message) {
    if (!condition) {
        std::cerr << "FAIL: " << message << '\n';
        std::exit(1);
    }
}

std::vector<std::uint8_t> hex(std::string_view value) {
    std::vector<std::uint8_t> output;
    output.reserve(value.size() / 2);
    for (std::size_t index = 0; index + 1 < value.size(); index += 2) {
        const auto digit = [](char character) {
            if (character >= '0' && character <= '9') return character - '0';
            if (character >= 'a' && character <= 'f') return character - 'a' + 10;
            return character - 'A' + 10;
        };
        output.push_back(static_cast<std::uint8_t>(
            (digit(value[index]) << 4) | digit(value[index + 1])));
    }
    return output;
}

struct FakeGrantCache final {
    std::optional<std::vector<std::uint8_t>> bytes;
    bool failStore = false;
    bool failClear = false;
    bool failFenceStore = false;
    bool failFenceClear = false;
    bool wrongUser = false;
    bool clearAttempted = false;
    bool grantClearObservedDeletionFence = false;
    bool cleared = false;
    std::size_t loadCount = 0;
    WindowsAccountDeletionFenceState deletionFence =
        WindowsAccountDeletionFenceState::absent;

    WindowsCommercialAccessStorage storage() {
        return {
            .loadGrant = [this]() -> std::optional<std::vector<std::uint8_t>> {
                ++loadCount;
                if (wrongUser || !bytes) return std::nullopt;
                return *bytes;
            },
            .storeGrant = [this](std::span<const std::uint8_t> value) {
                if (failStore) return false;
                bytes = std::vector<std::uint8_t>(value.begin(), value.end());
                return true;
            },
            .clearGrant = [this] {
                clearAttempted = true;
                grantClearObservedDeletionFence =
                    deletionFence != WindowsAccountDeletionFenceState::absent;
                if (failClear) return false;
                cleared = true;
                bytes.reset();
                return true;
            },
            .loadAccountDeletionFence = [this] { return deletionFence; },
            .storeAccountDeletionFence = [this](WindowsAccountDeletionFenceState state) {
                if (failFenceStore) return false;
                deletionFence = state;
                return true;
            },
            .clearAccountDeletionFence = [this] {
                if (failFenceClear) return false;
                deletionFence = WindowsAccountDeletionFenceState::absent;
                return true;
            },
            .deviceThumbprint = [] {
                std::array<std::uint8_t, 32> value{};
                value.fill(0x44);
                return std::optional<std::array<std::uint8_t, 32>>(value);
            },
            .deviceProofCompleted = [](WindowsListenerFence) { return true; },
        };
    }
};

constexpr std::string_view kToken =
    "eyJhbGciOiJFUzI1NiIsInR5cCI6IlNDLUxJQ0VOU0UtdjEiLCJraWQiOiJ0ZXN0LWtleS0xIn0."
    "eyJhdWQiOiJjb20uc3VwZXJjb25uZWN0Lm1hYyIsImNuZiI6IlJFUkVSRVJFUkVSRVJFUkVSRVJF"
    "UkVSRVJFUkVSRVJFUkVSRVJFUkVSRVEiLCJleHAiOjIwMDAwMDAwNjAsImdyYWNlX3VudGlsIjoy"
    "MDAxMjA5NjYwLCJncmFudCI6InN1cHBvcnRlciIsImlhdCI6MTk5OTk5OTk3MCwiaXNzIjoiaHR0"
    "cHM6Ly9saWNlbnNlLnN1cGVyY29ubmVjdC5leGFtcGxlIiwianRpIjoidG9rZW4tMSIsInN1YiI6"
    "ImFjY291bnQtb3BhcXVlLTEiLCJ2ZXIiOjR9."
    "jLfmsBYfXxW2PK8EXne1B2DGAxFYi3lR37xC50dX8Mw10Gh8bl540LPFeTvsVZFP3OoyMqqaWdxK"
    "AKgh7W8ruQ";

WindowsCommercialAccessConfig config() {
    return {
        .publicKeySec1 = hex(
            "041e18532fd4754c02f3041d9c75ceb33b83ffd81ac7ce4fe882ccb1c98bc5896ea46c311c4e"
            "2ff40dd96a3653e6e45445d32dfe486eced75c7a90c6a18881c0a3"
        ),
        .issuer = "https://license.superconnect.example",
        .audience = "com.superconnect.mac",
    };
}

void strict_email_dtos() {
    using namespace superconnect;
    const EmailCodeRequest email{.email = "person@domain.example"};
    require(
        serialize_email_code_request(email) == R"({"email":"person@domain.example"})",
        "email request serialization is canonical"
    );
    require(parse_email_code_request(R"({"email":"person@domain.example"})").has_value(),
            "canonical email request parses");
    require(!parse_email_code_request(R"({"email":"person@domain.example","extra":1})"),
            "email request rejects unknown field");
    require(!parse_email_code_request(R"({"email":"person@domain.example","email":"other"})"),
            "email request rejects duplicate field");
    require(!parse_email_code_request(R"({"email":1})"), "email request rejects wrong type");
    const std::string oversizedJson = std::string(R"({"email":"")")
        + std::string(1'020, 'a') + "\"}";
    require(oversizedJson.size() > kEmailActivationMaxJsonBytes
                && !parse_email_code_request(oversizedJson),
            "email DTO rejects payloads above the one KiB bound");

    const auto accepted = parse_email_code_accepted(
        R"({"contract":"SC-EMAIL-ACTIVATION-v1","requestId":"req-1","expiresAtUnixSeconds":2000000600,"resendAfterUnixSeconds":2000000060})"
    );
    require(accepted && accepted->requestId == "req-1", "code response parses exact shape");
    require(!parse_email_code_accepted(
                R"({"contract":"SC-EMAIL-ACTIVATION-v1","requestId":"req-1","expiresAtUnixSeconds":2000000600,"resendAfterUnixSeconds":2000000060,"x":0})"
            ),
            "code response rejects extra field");
    require(!parse_email_code_accepted(
                R"({"contract":"SC-EMAIL-ACTIVATION-v1","requestId":"req-1","expiresAtUnixSeconds":2000000600,"resendAfterUnixSeconds":2000000601})"
            ),
            "code response rejects invalid time ordering");

    auto code = CodeBuffer::from("123456");
    require(code.has_value(), "six-digit code enters fixed buffer");
    VerifyCodeRequest verifyRequest("req-1", std::move(*code));
    require(
        serialize_verify_code_request(verifyRequest)
            == R"({"requestId":"req-1","code":"123456"})",
        "verify request serialization is canonical"
    );
    require(!parse_verify_code_request(R"({"requestId":"req-1","code":"12345"})"),
            "verify request rejects short code");
    require(parse_verify_code_request(
                R"({"requestId":"req-1","code":"123456"})"
            ).has_value(),
            "verify request parses exact code shape");

    require(parse_account_session(
                R"({"contract":"SC-EMAIL-ACTIVATION-v1","sessionToken":"signed-session","expiresAtUnixSeconds":2000001500})"
            ).has_value(),
            "account session parses exact shape");
    require(!parse_account_session(
                R"({"contract":"SC-EMAIL-ACTIVATION-v1","sessionToken":"signed-session","expiresAtUnixSeconds":2000001500,"grant":"supporter"})"
            ),
            "account session rejects grant leakage");
}

void activation_state_fences_and_wipes() {
    using namespace superconnect;
    std::string codeJson;
    std::string verifyJson;
    bool checkoutOpened = false;
    EmailActivationClient client({
        .sendEmailCodeRequest = [&codeJson](ActivationOperation, std::string_view json) {
            codeJson = json;
            return true;
        },
        .sendEmailCodeVerification = [&verifyJson](ActivationOperation, std::string_view json) {
            verifyJson = json;
            return true;
        },
        .sendEmailCodeRequestAsync = {},
        .sendEmailCodeVerificationAsync = {},
        .openApprovedDirectCheckout = [&checkoutOpened](ActivationOperation) {
            checkoutOpened = true;
            return true;
        },
    });

    const auto first = client.request_email_code("person@domain.example");
    require(first.valid() && client.snapshot().state == EmailActivationState::requestingEmailCode,
            "request code owns an operation and requesting state");
    require(codeJson == R"({"email":"person@domain.example"})",
            "transport receives only canonical request JSON");
    const auto replacement = client.request_email_code("second@domain.example");
    require(replacement.valid() && replacement != first, "replacement advances operation fence");
    require(client.apply_email_code_response(first, R"({"contract":"SC-EMAIL-ACTIVATION-v1","requestId":"stale","expiresAtUnixSeconds":2000000600,"resendAfterUnixSeconds":2000000060})")
                == EmailActivationResponse::stale,
            "late code response is ignored");
    require(client.apply_email_code_response(replacement, R"({"contract":"SC-EMAIL-ACTIVATION-v1","requestId":"req-1","expiresAtUnixSeconds":2000000600,"resendAfterUnixSeconds":2000000060})")
                == EmailActivationResponse::accepted,
            "matching code response enters awaiting state");

    auto code = CodeBuffer::from("123456");
    require(code.has_value(), "test code created");
    const auto verification = client.verify_email_code(std::move(*code), 2'000'000'010);
    require(verification.valid() && code->all_zero_for_testing(),
            "caller code owner is cleared after move");
    require(verifyJson == R"({"requestId":"req-1","code":"123456"})",
            "verification transport receives exact request JSON");
    require(client.code_buffer_is_clear_for_testing(), "client code buffer is wiped after send");
    require(client.apply_session_response(
                verification,
                R"({"contract":"SC-EMAIL-ACTIVATION-v1","sessionToken":"signed-session","expiresAtUnixSeconds":2000001500})",
                2'000'000'700
            ) == EmailActivationResponse::accepted,
            "matching session response enters account-authenticated state");
    require(client.snapshot().state == EmailActivationState::accountAuthenticated,
            "email code creates account session only");
    require(client.account_bearer(2'000'000'700) == "Bearer signed-session",
            "account session uses exact Bearer credential");
    require(!client.account_bearer(2'000'001'500), "expired account session is rejected");

    require(client.begin_payment_or_restore(), "payment/restore is a separate state");
    require(client.begin_device_enrollment(), "device enrollment follows service payment fact");
    require(client.begin_grant_refresh(), "grant refresh follows device enrollment");
    require(client.snapshot().state == EmailActivationState::refreshingGrant,
            "grant refresh is not implied by email authentication");

    const auto checkout = client.open_approved_direct_checkout();
    require(checkout.valid() && checkoutOpened, "approved checkout is an external effect");
    require(client.observe_direct_checkout_return(checkout), "checkout return is fenced");
    require(client.snapshot().state == EmailActivationState::verifyingPaymentOrRestore,
            "checkout callback cannot self-authorize");
}

void account_deletion_preserves_session_until_current_completion() {
    using namespace superconnect;
    EmailActivationClient client({
        .sendEmailCodeRequest = [](ActivationOperation, std::string_view) { return true; },
        .sendEmailCodeVerification = [](ActivationOperation, std::string_view) { return true; },
        .sendEmailCodeRequestAsync = {},
        .sendEmailCodeVerificationAsync = {},
        .openApprovedDirectCheckout = {},
    });
    const auto authenticate = [&client](std::string_view requestId, std::string_view token) {
        const auto request = client.request_email_code("person@domain.example");
        const std::string accepted =
            std::string(R"({"contract":"SC-EMAIL-ACTIVATION-v1","requestId":")")
            + std::string(requestId)
            + R"(","expiresAtUnixSeconds":2000000600,"resendAfterUnixSeconds":2000000060})";
        require(client.apply_email_code_response(request, accepted)
                    == EmailActivationResponse::accepted,
                "deletion test enters code-awaiting state");
        auto code = CodeBuffer::from("123456");
        require(code.has_value(), "deletion test code created");
        const auto verification = client.verify_email_code(std::move(*code), 2'000'000'010);
        const std::string session =
            std::string(R"({"contract":"SC-EMAIL-ACTIVATION-v1","sessionToken":")")
            + std::string(token)
            + R"(","expiresAtUnixSeconds":2000001500})";
        require(client.apply_session_response(verification, session, 2'000'000'700)
                    == EmailActivationResponse::accepted,
                "deletion test creates an account-control session");
    };

    authenticate("req-delete-1", "session-delete-1");
    const auto previous = client.snapshot().operation;
    const auto deletion = client.begin_account_deletion();
    require(deletion.valid() && deletion.operation > previous.operation
                && deletion.generation > previous.generation,
            "delete request advances the operation and generation fence");
    require(client.snapshot().state == EmailActivationState::deletingAccount
                && client.account_bearer(2'000'000'700) == "Bearer session-delete-1",
            "request start preserves the current account session");
    require(!client.fail_account_deletion(previous),
            "stale failure cannot replace the current delete operation");
    bool cleanupCalled = false;
    const auto failedCompletion = apply_windows_account_deletion_completion(
        client,
        deletion,
        {false, 500, R"({"error":"unavailable"})"},
        [&cleanupCalled] { cleanupCalled = true; return true; }
    );
    require(failedCompletion.currentOperationHandled
                && !failedCompletion.cleanupComplete && !cleanupCalled,
            "server failure preserves local account data");
    const auto failed = client.snapshot();
    require(failed.state == EmailActivationState::accountAuthenticated
                && failed.operation == deletion
                && client.account_bearer(2'000'000'700) == "Bearer session-delete-1",
            "server failure preserves session and never resurrects an old operation identity");
    const auto duplicateCompletion = apply_windows_account_deletion_completion(
        client,
        deletion,
        {true, 204, {}},
        [&cleanupCalled] { cleanupCalled = true; return true; }
    );
    require(!duplicateCompletion.currentOperationHandled
                && !duplicateCompletion.cleanupComplete && !cleanupCalled,
            "a delayed duplicate success cannot complete after failure");

    const auto staleDeletion = client.begin_account_deletion();
    require(staleDeletion.valid(), "replacement deletion begins from authenticated settings");
    client.cancel();
    authenticate("req-delete-2", "session-delete-2");
    const auto staleCompletion = apply_windows_account_deletion_completion(
        client,
        staleDeletion,
        {true, 204, {}},
        [&cleanupCalled] { cleanupCalled = true; return true; }
    );
    require(!staleCompletion.currentOperationHandled
                && !staleCompletion.cleanupComplete && !cleanupCalled
                && client.account_bearer(2'000'000'700) == "Bearer session-delete-2",
            "old-session completion cannot clear a replacement session");

    const auto currentDeletion = client.begin_account_deletion();
    bool grantCachePresent = true;
    bool pendingCheckoutPresent = true;
    require(currentDeletion.valid(), "current deletion operation remains valid");
    const auto currentCompletion = apply_windows_account_deletion_completion(
        client,
        currentDeletion,
        {true, 204, {}},
        [&] {
            require(
                client.snapshot().state == EmailActivationState::deletingAccount
                    && client.account_bearer(2'000'000'700) == "Bearer session-delete-2",
                "external cleanup runs after an unlocked current-session claim");
            cleanupCalled = true;
            grantCachePresent = false;
            pendingCheckoutPresent = false;
            return false;
        }
    );
    require(currentCompletion.currentOperationHandled && !currentCompletion.cleanupComplete,
            "current server completion reports partial local cleanup");
    require(cleanupCalled && !grantCachePresent && !pendingCheckoutPresent
                && client.snapshot().state == EmailActivationState::locked
                && !client.snapshot().sessionPresent
                && !client.account_bearer(2'000'000'700),
            "verified completion orders local cleanup before locked projection");
}

void commercial_grant_gate_and_dpapi_seam() {
    const auto token = std::vector<std::uint8_t>(kToken.begin(), kToken.end());
    const WindowsListenerFence fence{.operation = 41, .generation = 7};
    FakeGrantCache noProof;
    auto noProofStorage = noProof.storage();
    noProofStorage.deviceProofCompleted = {};
    WindowsCommercialAccess noProofAccess(config(), std::move(noProofStorage));
    require(!noProofAccess.accept_signed_grant(
                fence, token, 2'000'000'000, 2'000'000'000),
            "a valid token without completed device proof remains locked");
    require(!noProofAccess.listener_allowed(fence, 2'000'000'000, 2'000'000'000),
            "listener cannot start without a verified grant");

    FakeGrantCache cache;
    WindowsCommercialAccess access(config(), cache.storage());
    require(!access.authorized(), "no cache starts locked");
    require(access.accept_signed_grant(fence, token, 2'000'000'000, 2'000'000'000),
            "only a verifier-accepted signed grant authorizes");
    require(access.authorized() && cache.bytes.has_value(), "valid grant is cached through seam");
    require(access.listener_allowed(fence, 2'000'000'000, 2'000'000'000),
            "listener requires the exact grant operation fence");
    require(!access.listener_allowed({fence.operation, fence.generation + 1}, 2'000'000'000, 2'000'000'000),
            "late listener generation is fenced");
    const auto authorization = access.authorization();
    require(authorization && authorization->verified().version == 4,
            "authorization receipt contains only verified grant metadata");

    WindowsCommercialAccess restored(config(), cache.storage());
    require(restored.restore_cached_grant(fence, 2'000'000'000, 2'000'000'000),
            "cache restore re-verifies the signed grant");
    access.clear_or_revoke();
    require(!access.authorized() && !access.listener_allowed(fence, 2'000'000'000, 2'000'000'000)
                && cache.cleared,
            "revoke clears cache and stops listener permission");

    FakeGrantCache tampered;
    tampered.bytes = token;
    tampered.bytes->front() ^= 1;
    WindowsCommercialAccess tamperedAccess(config(), tampered.storage());
    require(!tamperedAccess.restore_cached_grant(fence, 2'000'000'000, 2'000'000'000)
                && tampered.cleared,
            "tampered cache remains locked and is cleared");

    FakeGrantCache wrongUser;
    wrongUser.bytes = token;
    wrongUser.wrongUser = true;
    WindowsCommercialAccess wrongUserAccess(config(), wrongUser.storage());
    require(!wrongUserAccess.restore_cached_grant(fence, 2'000'000'000, 2'000'000'000),
            "wrong-user DPAPI seam remains locked");

    FakeGrantCache wrongDevice;
    auto wrongDeviceConfig = config();
    wrongDeviceConfig.deviceThumbprint.fill(0x45);
    WindowsCommercialAccess wrongDeviceAccess(wrongDeviceConfig, wrongDevice.storage());
    require(!wrongDeviceAccess.accept_signed_grant(fence, token, 2'000'000'000, 2'000'000'000),
            "wrong device binding remains locked");

    FakeGrantCache expired;
    WindowsCommercialAccess expiredAccess(config(), expired.storage());
    require(!expiredAccess.accept_signed_grant(fence, token, 20'001'209'661, 20'001'209'661),
            "expired signed grant remains locked");
}

void durable_account_deletion_fence_survives_failed_cache_cleanup_and_restart() {
    const auto token = std::vector<std::uint8_t>(kToken.begin(), kToken.end());
    FakeGrantCache cache;
    superconnect::WindowsCommercialRuntimeAccountOwner accountOwner;
    {
        WindowsCommercialAccess access(config(), cache.storage());
        const WindowsListenerFence initialFence{.operation = 71, .generation = 11};
        require(accountOwner.accept_grant(
                    token, 2'000'000'000, true,
                    [&](std::span<const std::uint8_t> value, std::uint64_t trustedTime, bool) {
                        return access.accept_signed_grant(
                            initialFence, value, 2'000'000'000, trustedTime);
                    }),
                "restart fixture begins with a cached verifier-accepted grant");
        cache.failClear = true;
        superconnect::WindowsCommercialAccountDeletionCleanup cleanup;
        bool cleanupComplete = true;
        accountOwner.complete_account_deletion([&] {
            cleanup = access.begin_account_deletion_cleanup();
            cleanupComplete = access.finish_account_deletion_cleanup(cleanup, true);
        });
        require(cleanup.fencePersisted && !cleanup.grantCacheCleared
                    && cache.clearAttempted && cache.grantClearObservedDeletionFence
                    && cache.bytes.has_value(),
                "durable deletion fence precedes a failed old-grant removal");
        require(!cleanupComplete,
                "failed cache removal keeps the durable fence pending");
        const auto deleted = access.snapshot();
        require(!deleted.authorized && deleted.accountDeletionFenced
                    && deleted.accountDeletionCleanupPartial,
                "server-deleted account remains locked and surfaces partial cleanup");
        bool staleAcceptCalled = false;
        require(!accountOwner.accept_grant(
                    token, 2'000'000'000, true,
                    [&](std::span<const std::uint8_t>, std::uint64_t, bool) {
                        staleAcceptCalled = true;
                        return true;
                    }) && !staleAcceptCalled,
                "old access client cannot accept after account deletion starts");
    }

    cache.loadCount = 0;
    WindowsCommercialAccess restarted(config(), cache.storage());
    require(!restarted.restore_cached_grant(
                {.operation = 72, .generation = 12},
                2'000'000'000, 2'000'000'000)
                && cache.loadCount == 0 && cache.bytes.has_value(),
            "simulated restart denies stale DPAPI bytes before loading them");
    const auto restartedSnapshot = restarted.snapshot();
    require(restartedSnapshot.accountDeletionFenced
                && restartedSnapshot.accountDeletionCleanupPartial
                && !restartedSnapshot.authorized,
            "pending durable fence survives restart and remains fail-closed");

    superconnect::WindowsCommercialRuntimeAccountOwner restartedOwner;
    const auto acceptFreshGrant = [&](WindowsListenerFence fence) {
        return restartedOwner.accept_grant(
            token, 2'000'000'000, true,
            [&](std::span<const std::uint8_t> value, std::uint64_t trustedTime, bool) {
                return restarted.accept_signed_grant(
                    fence, value, 2'000'000'000, trustedTime);
            });
    };

    cache.failStore = true;
    require(!acceptFreshGrant({.operation = 73, .generation = 13})
                && cache.deletionFence == WindowsAccountDeletionFenceState::pendingCleanup,
            "failed new-grant write never clears the deletion fence");
    cache.failStore = false;
    cache.failFenceClear = true;
    require(!acceptFreshGrant({.operation = 74, .generation = 14})
                && cache.deletionFence == WindowsAccountDeletionFenceState::pendingCleanup
                && !restarted.authorized(),
            "successful grant storage remains locked when durable fence removal fails");
    cache.failFenceClear = false;
    require(acceptFreshGrant({.operation = 75, .generation = 15})
                && cache.deletionFence == WindowsAccountDeletionFenceState::absent
                && restarted.authorized(),
            "only a successfully stored verifier-accepted grant clears the fence");
}

void runtime_account_owner_serializes_delayed_grant_before_deletion() {
    superconnect::WindowsCommercialRuntimeAccountOwner owner;
    std::mutex coordinationMutex;
    std::condition_variable coordination;
    bool acceptEntered = false;
    bool releaseAccept = false;
    bool deletionAttempted = false;
    bool grantPresent = false;
    bool accepted = false;
    const std::array<std::uint8_t, 1> token{0x01};

    std::jthread accessWorker([&] {
        accepted = owner.accept_grant(
            token, 1, true,
            [&](std::span<const std::uint8_t>, std::uint64_t, bool) {
                std::unique_lock lock(coordinationMutex);
                acceptEntered = true;
                coordination.notify_all();
                coordination.wait(lock, [&] { return releaseAccept; });
                grantPresent = true;
                return true;
            });
    });
    {
        std::unique_lock lock(coordinationMutex);
        coordination.wait(lock, [&] { return acceptEntered; });
    }
    std::jthread deletionWorker([&] {
        {
            std::scoped_lock lock(coordinationMutex);
            deletionAttempted = true;
        }
        coordination.notify_all();
        owner.complete_account_deletion([&] { grantPresent = false; });
    });
    {
        std::unique_lock lock(coordinationMutex);
        coordination.wait(lock, [&] { return deletionAttempted; });
        releaseAccept = true;
    }
    coordination.notify_all();
    accessWorker.join();
    deletionWorker.join();
    require(accepted && owner.account_deleted() && !grantPresent,
            "an already-entered grant completes before deletion clears it");
}

void commercial_fence_owner_replaces_stale_grant() {
    using namespace superconnect;
    WindowsCommercialFenceOwner owner;
    const auto first = owner.issue();
    const auto replacement = owner.issue();
    require(first && replacement && first->valid() && replacement->valid(),
            "platform fence owner issues valid fences");
    require(replacement->operation > first->operation
                && replacement->generation > first->generation,
            "replacement fence is strictly monotonic");

    const auto token = std::vector<std::uint8_t>(kToken.begin(), kToken.end());
    FakeGrantCache cache;
    WindowsCommercialAccess access(config(), cache.storage());
    require(access.accept_signed_grant(
                *first, token, 2'000'000'000, 2'000'000'000),
            "first owner-issued grant is accepted");
    require(access.accept_signed_grant(
                *replacement, token, 2'000'000'000, 2'000'000'000),
            "replacement owner-issued grant is accepted");
    require(!access.listener_allowed(
                *first, 2'000'000'000, 2'000'000'000),
            "stale grant fence cannot keep the listener open");
    require(access.listener_allowed(
                *replacement, 2'000'000'000, 2'000'000'000),
            "replacement grant fence permits the listener");
    const auto snapshot = access.snapshot();
    require(snapshot.fenceBound && snapshot.listenerFence == *replacement,
            "commercial snapshot binds the replacement fence");

    WindowsCommercialAccess restored(config(), cache.storage());
    const auto restoredFence = owner.issue();
    require(restoredFence && restored.restore_cached_grant(
                *restoredFence, 2'000'000'000, 2'000'000'000),
            "restore accepts the next owner-issued fence");
    require(restored.snapshot().listenerFence == *restoredFence,
            "restored grant binds the exact restore fence");
}

void activation_accepts_only_a_verified_grant_receipt() {
    using namespace superconnect;
    EmailActivationClient client({
        .sendEmailCodeRequest = [](ActivationOperation, std::string_view) { return true; },
        .sendEmailCodeVerification = [](ActivationOperation, std::string_view) { return true; },
        .sendEmailCodeRequestAsync = {},
        .sendEmailCodeVerificationAsync = {},
        .openApprovedDirectCheckout = {},
    });
    const auto codeRequest = client.request_email_code("person@domain.example");
    require(client.apply_email_code_response(
                codeRequest,
                R"({"contract":"SC-EMAIL-ACTIVATION-v1","requestId":"req-1","expiresAtUnixSeconds":2000000600,"resendAfterUnixSeconds":2000000060})"
            ) == EmailActivationResponse::accepted,
            "activation grant test enters code-awaiting state");
    auto code = CodeBuffer::from("123456");
    require(code.has_value(), "activation grant test code created");
    const auto verify = client.verify_email_code(std::move(*code), 2'000'000'010);
    require(client.apply_session_response(
                verify,
                R"({"contract":"SC-EMAIL-ACTIVATION-v1","sessionToken":"signed-session","expiresAtUnixSeconds":2000001500})",
                2'000'000'700
            ) == EmailActivationResponse::accepted,
            "activation grant test has account session");
    require(client.begin_payment_or_restore()
                && client.begin_device_enrollment()
                && client.begin_grant_refresh(),
            "activation grant test reaches refresh only after all account states");
    const auto refresh = client.snapshot().operation;

    const auto token = std::vector<std::uint8_t>(kToken.begin(), kToken.end());
    FakeGrantCache cache;
    WindowsCommercialAccess access(config(), cache.storage());
    const WindowsListenerFence fence{
        .operation = refresh.operation,
        .generation = refresh.generation,
    };
    require(access.accept_signed_grant(fence, token, 2'000'000'000, 2'000'000'000),
            "grant access verifies the signed device-bound response");
    const auto authorization = access.authorization();
    require(authorization && client.accept_verified_grant(
                refresh, *authorization, 2'000'000'000),
            "activation consumes only the verifier-owned grant receipt");
    require(client.snapshot().state == EmailActivationState::authorized,
            "authorized follows account session, device proof and signed grant");
    require(!client.accept_verified_grant(
                {refresh.operation, refresh.generation + 1}, *authorization, 2'000'000'000),
            "late grant response generation is rejected");
}

void grant_receipt_is_the_only_activation_authorizer() {
    using namespace superconnect;
    EmailActivationClient client;
    const auto request = client.request_email_code("person@domain.example");
    require(!request.valid(), "missing transport fails closed");
    auto checkout = EmailActivationClient({
        .sendEmailCodeRequest = {},
        .sendEmailCodeVerification = {},
        .sendEmailCodeRequestAsync = {},
        .sendEmailCodeVerificationAsync = {},
        .openApprovedDirectCheckout = [](ActivationOperation) { return true; },
    });
    const auto operation = checkout.open_approved_direct_checkout();
    require(operation.valid() && checkout.observe_direct_checkout_return(operation),
            "direct checkout return remains a provider verification state");
    require(checkout.snapshot().state != EmailActivationState::authorized,
            "checkout callback cannot create authorized state");
}

}  // namespace

int main() {
    strict_email_dtos();
    activation_state_fences_and_wipes();
    account_deletion_preserves_session_until_current_completion();
    commercial_grant_gate_and_dpapi_seam();
    durable_account_deletion_fence_survives_failed_cache_cleanup_and_restart();
    runtime_account_owner_serializes_delayed_grant_before_deletion();
    commercial_fence_owner_replaces_stale_grant();
    activation_accepts_only_a_verified_grant_receipt();
    grant_receipt_is_the_only_activation_authorizer();
    std::cout << "ok: Windows email activation, grant fencing and cache seam are fail-closed\n";
}
