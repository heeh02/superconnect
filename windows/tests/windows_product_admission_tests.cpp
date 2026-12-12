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
    require(superconnect::windows_product_profile_valid(),
            "the selected product profile must work on a fresh installation");
#if defined(SUPERCONNECT_EXPECT_G1_MAC_PEER_INTERNAL)
    require(superconnect::windows_product_runtime_composition().profile
                == superconnect::WindowsRuntimeProfile::g1MacPeerInternal,
            "internal target must use its test namespace");
    require(superconnect::windows_product_composition().internalTest,
            "internal target must remain visibly marked");
    std::cout << "PASS: isolated G1 Mac-peer receiver/source admission\n";
#elif defined(SUPERCONNECT_EXPECT_WINDOWS_LINUX_DEVELOPMENT_INTERNAL)
    require(superconnect::windows_product_runtime_composition().profile
                == superconnect::WindowsRuntimeProfile::windowsLinuxDevelopmentInternal,
            "development target must use its test namespace");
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
    require(superconnect::windows_product_runtime_composition().profile
                == superconnect::WindowsRuntimeProfile::standard,
            "Standard must use the public listener and peer namespace");
    require(superconnect::windows_product_composition().supportsInputReturn,
            "Standard supports input with negotiated peer consent");
    require(!superconnect::windows_product_composition().internalTest,
            "Standard identity must remain production-only");
    std::cout << "PASS: Standard is ready for normal device pairing\n";
#endif
    return 0;
}
