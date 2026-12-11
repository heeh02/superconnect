#include "AndroidCoreAbiObserver.h"

#include <fcntl.h>
#include <signal.h>
#include <string.h>
#include <unistd.h>

namespace {

#if defined(__aarch64__) || defined(_M_ARM64)
constexpr const char* kExpectedArchitecture = "\"architecture\":\"arm64\"";
#elif defined(__x86_64__) || defined(_M_X64)
constexpr const char* kExpectedArchitecture = "\"architecture\":\"x86_64\"";
#else
#error "Unsupported Core ABI observer host architecture"
#endif

int valid_file_observation() {
    char path[] = "/tmp/sc-android-core-abi-fd.XXXXXX";
    const int descriptor = mkstemp(path);
    if (descriptor < 0) return 10;
    (void)unlink(path);
    const int status = sc_android_core_abi_observe_fd_v1(descriptor);
    if (status != 0 || fcntl(descriptor, F_GETFD) < 0) {
        (void)close(descriptor);
        return 11;
    }
    if (lseek(descriptor, 0, SEEK_SET) != 0) {
        (void)close(descriptor);
        return 12;
    }
    char buffer[4096];
    const ssize_t length = read(descriptor, buffer, sizeof(buffer) - 1);
    (void)close(descriptor);
    if (length <= 0) return 13;
    buffer[length] = '\0';
    if (strstr(buffer, "\"platform\":\"android\"") == nullptr
        || strstr(buffer, kExpectedArchitecture) == nullptr) return 14;
    return 0;
}

int failed_pipe_does_not_close_caller() {
    int descriptors[2];
    if (pipe(descriptors) != 0) return 20;
    (void)close(descriptors[0]);
    const auto previous = signal(SIGPIPE, SIG_IGN);
    const int status = sc_android_core_abi_observe_fd_v1(descriptors[1]);
    const int caller_open = fcntl(descriptors[1], F_GETFD);
    (void)signal(SIGPIPE, previous);
    (void)close(descriptors[1]);
    return status != 0 && caller_open >= 0 ? 0 : 21;
}

}  // namespace

int main() {
    int status = valid_file_observation();
    if (status != 0) return status;
    if (sc_android_core_abi_observe_fd_v1(-1) == 0) return 30;
    int closed = dup(STDOUT_FILENO);
    if (closed < 0) return 31;
    (void)close(closed);
    if (sc_android_core_abi_observe_fd_v1(closed) == 0) return 32;
    return failed_pipe_does_not_close_caller();
}
