#include "win/windows_single_instance.hpp"

#ifdef _WIN32

#include <string>

namespace superconnect {

WindowsSingleInstance::~WindowsSingleInstance() {
    if (mutex_ != nullptr) CloseHandle(mutex_);
}

WindowsSingleInstance::StartResult WindowsSingleInstance::acquire(std::wstring_view mutexName) {
    if (mutex_ != nullptr || mutexName.empty()
        || mutexName.size() > 128
        || mutexName.find(L'\0') != std::wstring_view::npos) {
        return StartResult::unavailable;
    }
    const std::wstring ownedMutexName(mutexName);
    HANDLE mutex = CreateMutexW(nullptr, TRUE, ownedMutexName.c_str());
    if (mutex == nullptr) return StartResult::unavailable;
    if (GetLastError() == ERROR_ALREADY_EXISTS) {
        CloseHandle(mutex);
        return StartResult::alreadyRunning;
    }
    mutex_ = mutex;
    return StartResult::primary;
}

}  // namespace superconnect

#endif
