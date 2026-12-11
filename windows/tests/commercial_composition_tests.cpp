#include "commercial/windows_checkout_callback.hpp"
#include "commercial/windows_license_service_wire.hpp"
#include "win/windows_commercial_http.hpp"
#include "win/windows_commercial_composition.hpp"

#include <algorithm>
#include <condition_variable>
#include <cstdint>
#include <cstdlib>
#include <mutex>
#include <optional>
#include <string>
#include <string_view>
#include <thread>
#include <utility>
#include <vector>

namespace {

void require(bool condition) {
    if (!condition) std::abort();
}

void checkout_callback_cannot_resurrect_reference_after_delete_204() {
    using namespace superconnect;
    std::mutex flowMutex;
    bool accountDeletionInFlight = true;
    bool accountDeletionFenced = false;
    bool referencePersisted = true;
    std::optional<std::string> pendingTransactionId = "txn_before-delete";
    std::optional<ActivationOperation> checkoutOperation;
    EmailActivationSnapshot activation;

    std::mutex readyMutex;
    std::condition_variable ready;
    bool callbackStarted = false;
    std::unique_lock deletionLock(flowMutex);
    std::jthread callback([&] {
        {
            std::scoped_lock lock(readyMutex);
            callbackStarted = true;
        }
        ready.notify_one();
        std::scoped_lock lock(flowMutex);
        if (windows_checkout_callback_may_persist(
                accountDeletionInFlight, accountDeletionFenced,
                checkoutOperation, activation)) {
            referencePersisted = true;
            pendingTransactionId = "txn_raced-after-delete";
        }
    });
    {
        std::unique_lock lock(readyMutex);
        ready.wait(lock, [&] { return callbackStarted; });
    }

    // Accepted empty 204 keeps the callback blocked while the durable fence is persisted and
    // both checkout-reference owners are cleared under the same flow lock.
    accountDeletionFenced = true;
    referencePersisted = false;
    pendingTransactionId.reset();
    checkoutOperation.reset();
    accountDeletionInFlight = false;
    deletionLock.unlock();
    callback.join();
    require(!referencePersisted && !pendingTransactionId);

    const ActivationOperation newCheckout{901, 902};
    checkoutOperation = newCheckout;
    activation.state = EmailActivationState::openingDirectCheckout;
    activation.operation = newCheckout;
    require(!windows_checkout_callback_may_persist(
        false, true, checkoutOperation, activation));
    activation.sessionPresent = true;
    require(windows_checkout_callback_may_persist(
        false, true, checkoutOperation, activation));
    referencePersisted = true;
    pendingTransactionId = "txn_new-explicit-checkout";
    require(referencePersisted && pendingTransactionId == "txn_new-explicit-checkout");
}

}  // namespace

int main() {
    using namespace superconnect;

    checkout_callback_cannot_resurrect_reference_after_delete_204();

    require(parse_windows_checkout_transaction(
                "superconnect://checkout?transactionId=txn_ABC-123")
            == "txn_ABC-123");
    require(parse_windows_checkout_transaction(
                "superconnect://checkout?transactionId=txn_a%2Db") == "txn_a-b");
    require(!parse_windows_checkout_transaction(
        "superconnect://checkout?transactionId=txn_a&extra=1"));
    require(!parse_windows_checkout_transaction(
        "superconnect://checkout?transactionId=txn_a+b"));
    require(!parse_windows_checkout_transaction(
        "superconnect://other?transactionId=txn_a"));

    require(windows_store_verification_json("txn_ABC-123")
            == R"({"storefront":"approved-direct-checkout","checkoutSessionId":"txn_ABC-123"})");
    require(windows_commercial_authorization_header("Bearer signed-session")
            == "Authorization: Bearer signed-session\r\n");
    require(windows_commercial_authorization_header("Bearer Bearer signed-session").empty());
    require(kWindowsAccountDeletionPath == "/v1/account/delete");
    require(kWindowsAccountDeletionBody == R"({"confirm":true})");
    require(windows_commercial_empty_204_response(204, std::nullopt, 0));
    require(windows_commercial_empty_204_response(204, 0, 0));
    require(!windows_commercial_empty_204_response(204, 1, 0));
    require(!windows_commercial_empty_204_response(204, std::nullopt, 1));
    require(!windows_commercial_empty_204_response(200, std::nullopt, 0));
    require(windows_account_deletion_response_accepted({true, 204, {}}));
    require(!windows_account_deletion_response_accepted({true, 204, "{}"}));
    require(!windows_account_deletion_response_accepted({true, 200, {}}));
    require(!windows_account_deletion_response_accepted({false, 204, {}}));

    std::vector<std::uint8_t> configurationKey(65, 0x22);
    configurationKey.front() = 0x04;
    WindowsCommercialComposition composition({
        "https://license.test", "issuer", kWindowsCommercialAudience,
        std::move(configurationKey),
    });
    require(!composition.open_checkout());
    std::vector<std::uint8_t> invalidOriginKey(65, 0x22);
    invalidOriginKey.front() = 0x04;
    require(!WindowsCommercialServiceConfiguration{
        "https://license.test/", "issuer", kWindowsCommercialAudience,
        std::move(invalidOriginKey),
    }.configured());
    require(composition.activation().snapshot().state == EmailActivationState::locked);

    require(windows_device_challenge_json(
                WindowsCommercialDeviceOperation::enroll, "com.superconnect.windows")
            == R"({"operation":"enroll","audience":"com.superconnect.windows"})");

    std::vector<std::uint8_t> publicKey(65, 0x22);
    publicKey.front() = 0x04;
    const auto encoded = windows_base64url_encode(publicKey);
    require(encoded && windows_base64url_decode(*encoded, 65) == publicKey);
    WindowsCommercialDeviceProof proof{
        "dev_1", publicKey, std::vector<std::uint8_t>{0x30, 0x03, 0x02, 0x01, 0x01},
    };
    require(windows_device_proof_json(proof).has_value());

    WindowsCommercialDeviceChallenge challenge{
        WindowsCommercialDeviceOperation::refresh,
        "com.superconnect.windows",
        "ch_1",
        {},
        2'000'000'300,
        2'000'000'000,
    };
    challenge.nonce.fill(0x33);
    const auto message = windows_device_proof_message(challenge, publicKey);
    require(message && message->size() == 18 + 1 + 1 + 2 + challenge.audience.size()
            + 2 + challenge.challengeId.size() + 32 + 8 + 65);
    require(std::equal(
        message->begin(), message->begin() + 18,
        std::string_view("SC-DEVICE-PROOF-v1").begin()));
    require((*message)[18] == 0 && (*message)[19] == 2);

    require(parse_windows_payment_verification(
                R"({"contract":"SC-LICENSE-HTTP-v1","verified":true,"changed":false,"authenticatedServerTimeUnixSeconds":2000000000})")
            .has_value());
    require(parse_windows_device_challenge(
                R"({"contract":"SC-LICENSE-HTTP-v1","operation":"refresh","audience":"com.superconnect.windows","challengeId":"ch_1","nonceBase64URL":"MzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzM","expiresAtUnixSeconds":2000000300,"authenticatedServerTimeUnixSeconds":2000000000})",
                WindowsCommercialDeviceOperation::refresh, "com.superconnect.windows")
            .has_value());
    require(parse_windows_device_enrollment(
                R"({"contract":"SC-LICENSE-HTTP-v1","deviceKeyThumbprintBase64URL":"IiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiI","changed":true,"authenticatedServerTimeUnixSeconds":2000000000})")
            .has_value());
    require(parse_windows_grant_response(
                R"({"contract":"SC-LICENSE-HTTP-v1","token":"eyJhbGciOiJFUzI1NiJ9","authenticatedServerTimeUnixSeconds":2000000000})")
            .has_value());
    return 0;
}
