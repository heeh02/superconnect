#include "win/windows_single_instance.hpp"

#ifdef _WIN32

#include "commercial/windows_checkout_callback.hpp"

#include <shellapi.h>

#include <cstddef>
#include <cstdint>
#include <limits>
#include <string>

namespace superconnect {
namespace {

constexpr DWORD kForwardTimeoutMilliseconds = 5'000;
constexpr int kWindowSearchAttempts = 50;

bool forward_checkout_callback(
    std::wstring_view windowClassName,
    std::wstring_view checkoutCallback
) {
    if (windowClassName.empty() || checkoutCallback.empty()
        || checkoutCallback.size() > 2'048
        || checkoutCallback.size() > (std::numeric_limits<DWORD>::max() / sizeof(wchar_t)) - 1) {
        return false;
    }
    HWND window = nullptr;
    const std::wstring className(windowClassName);
    for (int attempt = 0; attempt < kWindowSearchAttempts && window == nullptr; ++attempt) {
        window = FindWindowW(className.c_str(), nullptr);
        if (window == nullptr) Sleep(100);
    }
    if (window == nullptr) return false;
    COPYDATASTRUCT data{
        .dwData = static_cast<ULONG_PTR>(kWindowsCheckoutCopyDataId),
        .cbData = static_cast<DWORD>((checkoutCallback.size() + 1) * sizeof(wchar_t)),
        .lpData = const_cast<wchar_t*>(checkoutCallback.data()),
    };
    DWORD_PTR response = 0;
    const auto delivered = SendMessageTimeoutW(
        window, WM_COPYDATA, 0, reinterpret_cast<LPARAM>(&data),
        SMTO_ABORTIFHUNG | SMTO_BLOCK, kForwardTimeoutMilliseconds, &response);
    return delivered != 0 && response != 0;
}

}  // namespace

std::optional<WindowsCommandLineArguments> windows_command_line_arguments() {
    int argumentCount = 0;
    LPWSTR* arguments = CommandLineToArgvW(GetCommandLineW(), &argumentCount);
    if (arguments == nullptr) return std::nullopt;
    WindowsCommandLineArguments result;
    if (argumentCount == 1) {
        result.hasCheckoutCallback = false;
    } else if (argumentCount == 2) {
        result.hasCheckoutCallback = true;
        result.checkoutCallback = arguments[1];
    } else {
        LocalFree(arguments);
        return std::nullopt;
    }
    LocalFree(arguments);
    return result;
}

WindowsSingleInstance::~WindowsSingleInstance() {
    if (mutex_ != nullptr) CloseHandle(mutex_);
}

WindowsSingleInstance::StartResult WindowsSingleInstance::acquire_or_forward(
    std::wstring_view windowClassName,
    std::wstring_view checkoutCallback,
    std::wstring_view mutexName
) {
    if (mutex_ != nullptr || windowClassName.empty() || mutexName.empty()
        || mutexName.size() > 128
        || mutexName.find(L'\0') != std::wstring_view::npos) {
        return StartResult::unavailable;
    }
    const std::wstring ownedMutexName(mutexName);
    HANDLE mutex = CreateMutexW(nullptr, TRUE, ownedMutexName.c_str());
    if (mutex == nullptr) return StartResult::unavailable;
    if (GetLastError() == ERROR_ALREADY_EXISTS) {
        CloseHandle(mutex);
        if (checkoutCallback.empty()) return StartResult::alreadyRunning;
        return forward_checkout_callback(windowClassName, checkoutCallback)
            ? StartResult::forwarded : StartResult::unavailable;
    }
    mutex_ = mutex;
    return StartResult::primary;
}

}  // namespace superconnect

#endif
