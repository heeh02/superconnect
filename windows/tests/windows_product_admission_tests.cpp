#include "product/windows_product_composition.hpp"
#include "win/windows_product_admission.hpp"

#include <cstdlib>
#include <iostream>
#include <string_view>

namespace {

void require(bool condition, const char* message) {
    if (!condition) {
        std::cerr << "FAIL: " << message << '\n';
        std::exit(1);
    }
}

}  // namespace

int main() {
#if defined(SUPERCONNECT_EXPECT_G1_MAC_PEER_INTERNAL)
    require(superconnect::windows_product_internal_test(),
            "internal target admission identity must be active");
    require(!superconnect::windows_product_uses_commercial_authorization(),
            "internal target must not fall back to Standard authorization");
    require(superconnect::windows_receiver_product_authorized(),
            "internal target receiver admission must be injected");
    require(superconnect::windows_source_product_authorized(),
            "internal target source admission must be injected");
    require(superconnect::windows_product_composition().internalTest,
            "internal target must remain visibly marked");
    std::cout << "PASS: isolated G1 Mac-peer receiver/source admission\n";
#elif defined(SUPERCONNECT_EXPECT_WINDOWS_LINUX_DEVELOPMENT_INTERNAL)
    require(superconnect::windows_product_internal_test(),
            "development target admission identity must be active");
    require(!superconnect::windows_product_uses_commercial_authorization(),
            "development target must not fall back to Standard authorization");
    require(superconnect::windows_receiver_product_authorized(),
            "development receiver admission must be injected");
    require(superconnect::windows_source_product_authorized(),
            "development source admission must be injected");
    require(superconnect::windows_product_composition().internalTest,
            "development target must remain visibly marked");
    require(!superconnect::windows_product_composition().supportsInputReturn,
            "development receiver must remain view-only");
    require(superconnect::windows_product_runtime_composition().receiverPort == 8890
                && superconnect::windows_product_runtime_composition().receiverLoopbackOnly,
            "development receiver must use its loopback listener");
    require(superconnect::windows_product_runtime_composition().singleInstanceMutexName
                != nullptr
                && std::wstring_view(
                       superconnect::windows_product_runtime_composition()
                           .singleInstanceMutexName)
                    == L"Local\\Superconnect.Internal.WindowsLinuxDevelopment.SingleInstance.v1",
            "development app must own a separate single-instance namespace");
    std::cout << "PASS: isolated Windows-Linux development receiver/source admission\n";
#else
    require(!superconnect::windows_product_internal_test(),
            "Standard must not acquire internal target identity");
    require(superconnect::windows_product_uses_commercial_authorization(),
            "Standard must retain its commercial authorization owner");
    require(!superconnect::windows_receiver_product_authorized(),
            "unconfigured Standard receiver must remain locked");
    require(!superconnect::windows_source_product_authorized(),
            "unconfigured Standard source must remain locked");
    require(!superconnect::windows_product_composition().internalTest,
            "Standard identity must remain production-only");
    std::cout << "PASS: missing Standard authorization fails closed\n";
#endif
    return 0;
}
