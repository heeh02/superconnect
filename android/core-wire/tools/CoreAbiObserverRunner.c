#include <dlfcn.h>
#include <errno.h>
#include <fcntl.h>
#include <inttypes.h>
#include <poll.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/types.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

enum { kMaximumObserverBytes = 60 * 1024 };

#if !defined(SC_MOBILE_CORE_ABI_RUN_TIMEOUT_MS)
#define SC_MOBILE_CORE_ABI_RUN_TIMEOUT_MS 10000
#endif

typedef int (*ObserveFdFunction)(int);

extern char** environ;

#if defined(__ANDROID__)
static const char kDescriptorPathFormat[] = "/proc/self/fd/%d";
#else
static const char kDescriptorPathFormat[] = "/dev/fd/%d";
#endif

static int valid_nonce(const char* value) {
    size_t index;
    if (value == NULL || strlen(value) != 64) return 0;
    for (index = 0; index < 64; ++index) {
        const char character = value[index];
        if (!((character >= '0' && character <= '9')
              || (character >= 'a' && character <= 'f'))) return 0;
    }
    return 1;
}

static int loader_environment_clean(void) {
    char** item;
    if (environ == NULL) return 0;
    for (item = environ; *item != NULL; ++item) {
        const char* value = *item;
        if (strncmp(value, "LD_", 3) == 0
            || strncmp(value, "DYLD_", 5) == 0
            || strncmp(value, "LIBPATH=", 8) == 0
            || strncmp(value, "SHLIB_PATH=", 11) == 0) {
            return 0;
        }
    }
    return 1;
}

static int monotonic_ns(uint64_t* output) {
    struct timespec value;
    if (output == NULL || clock_gettime(CLOCK_MONOTONIC, &value) != 0
        || value.tv_sec < 0 || value.tv_nsec < 0 || value.tv_nsec >= 1000000000L) {
        return 0;
    }
    *output = (uint64_t)value.tv_sec * UINT64_C(1000000000)
        + (uint64_t)value.tv_nsec;
    return 1;
}

static ObserveFdFunction load_observer(void* library) {
    ObserveFdFunction function = NULL;
    void* symbol;
    (void)dlerror();
    symbol = dlsym(library, "sc_android_core_abi_observe_fd_v1");
    if (symbol == NULL || dlerror() != NULL || sizeof(function) != sizeof(symbol)) {
        return NULL;
    }
    memcpy(&function, &symbol, sizeof(function));
    return function;
}

static int remaining_timeout_ms(uint64_t deadline) {
    uint64_t now;
    uint64_t remaining;
    if (!monotonic_ns(&now) || now >= deadline) return 0;
    remaining = deadline - now;
    remaining = (remaining + UINT64_C(999999)) / UINT64_C(1000000);
    return remaining > INT32_MAX ? INT32_MAX : (int)remaining;
}

static int read_observer(
    int descriptor,
    uint64_t deadline,
    char* output,
    size_t* length
) {
    int overflow = 0;
    char discard[1024];
    const int flags = fcntl(descriptor, F_GETFL, 0);
    if (flags < 0 || fcntl(descriptor, F_SETFL, flags | O_NONBLOCK) != 0) return 0;
    *length = 0;
    for (;;) {
        for (;;) {
            char* target = *length < kMaximumObserverBytes
                ? output + *length : discard;
            size_t capacity = *length < kMaximumObserverBytes
                ? kMaximumObserverBytes + 1 - *length : sizeof(discard);
            const ssize_t count = read(descriptor, target, capacity);
            if (count > 0) {
                if (*length < kMaximumObserverBytes) {
                    *length += (size_t)count;
                    if (*length > kMaximumObserverBytes) overflow = 1;
                } else {
                    overflow = 1;
                }
                continue;
            }
            if (count == 0) {
                if (overflow) return 0;
                return *length > 0 ? 1 : 2;
            }
            if (errno == EINTR) continue;
            if (errno != EAGAIN && errno != EWOULDBLOCK) return 0;
            break;
        }
        {
            struct pollfd ready;
            int result;
            const int timeout = remaining_timeout_ms(deadline);
            if (timeout <= 0) return 0;
            ready.fd = descriptor;
            ready.events = POLLIN | POLLHUP;
            ready.revents = 0;
            result = poll(&ready, 1, timeout);
            if (result > 0) continue;
            if (result == 0) return 0;
            if (errno != EINTR) return 0;
        }
    }
}

static void child_run(int read_descriptor, int write_descriptor, const char* library_path) {
    void* library;
    ObserveFdFunction observe;
    struct stat library_status;
    char descriptor_path[64];
    int library_descriptor;
    int path_length;
    int status = 66;
    (void)close(read_descriptor);
    (void)close(STDOUT_FILENO);
    (void)close(STDERR_FILENO);
    library_descriptor = open(
        library_path,
        O_RDONLY | O_CLOEXEC | O_NOFOLLOW
    );
    path_length = library_descriptor < 0 ? -1 : snprintf(
        descriptor_path,
        sizeof(descriptor_path),
        kDescriptorPathFormat,
        library_descriptor
    );
    if (library_descriptor < 0
        || fstat(library_descriptor, &library_status) != 0
        || !S_ISREG(library_status.st_mode)
        || path_length < 0
        || (size_t)path_length >= sizeof(descriptor_path)) {
        if (library_descriptor >= 0) (void)close(library_descriptor);
        (void)close(write_descriptor);
        _exit(68);
    }
    library = dlopen(descriptor_path, RTLD_NOW | RTLD_LOCAL);
    if (library == NULL) {
        (void)close(library_descriptor);
        (void)close(write_descriptor);
        _exit(75);
    }
    observe = load_observer(library);
    status = observe == NULL ? 67 : observe(write_descriptor);
    if (dlclose(library) != 0 && status == 0) status = 70;
    (void)close(library_descriptor);
    (void)close(write_descriptor);
    _exit(status == 0 ? 0 : 68);
}

static int wait_for_exact_child(pid_t child, int* status) {
    for (;;) {
        const pid_t waited = waitpid(child, status, 0);
        if (waited == child) return 1;
        if (waited < 0 && errno == EINTR) continue;
        return 0;
    }
}

static int wait_for_exact_child_until(
    pid_t child,
    int* status,
    uint64_t deadline
) {
    for (;;) {
        const pid_t waited = waitpid(child, status, WNOHANG);
        if (waited == child) return 1;
        if (waited < 0) {
            if (errno == EINTR) continue;
            return 0;
        }
        {
            const int remaining = remaining_timeout_ms(deadline);
            const int interval = remaining > 10 ? 10 : remaining;
            int result;
            if (interval <= 0) return 0;
            result = poll(NULL, 0, interval);
            if (result < 0 && errno != EINTR) return 0;
        }
    }
}

static void terminate_and_wait(pid_t child, int* status) {
    (void)kill(child, SIGKILL);
    (void)wait_for_exact_child(child, status);
}

static int write_envelope(
    const char* nonce,
    uint64_t started,
    uint64_t finished,
    const char* observer,
    size_t observer_length
) {
    if (fprintf(
            stdout,
            "{\"contract\":{\"name\":\"superconnect.mobile-core-abi-run-envelope\","
            "\"version\":1},\"nonce\":\"%s\",\"startedMonotonicNs\":%" PRIu64
            ",\"finishedMonotonicNs\":%" PRIu64 ",\"observer\":",
            nonce,
            started,
            finished
        ) < 0) return 0;
    if (fwrite(observer, 1, observer_length, stdout) != observer_length) return 0;
    return fputs("}\n", stdout) >= 0 && fflush(stdout) == 0 && !ferror(stdout);
}

int main(int argc, char** argv) {
    int descriptors[2];
    pid_t child;
    int child_status = 0;
    uint64_t started = 0;
    uint64_t finished = 0;
    uint64_t deadline;
    char observer[kMaximumObserverBytes + 1];
    size_t observer_length = 0;
    int read_ok;

    if (argc != 3 || !valid_nonce(argv[2]) || !loader_environment_clean()) return 64;
    if (pipe(descriptors) != 0) return 67;
    if (!monotonic_ns(&started)) {
        (void)close(descriptors[0]);
        (void)close(descriptors[1]);
        return 67;
    }
    deadline = started + (uint64_t)SC_MOBILE_CORE_ABI_RUN_TIMEOUT_MS * UINT64_C(1000000);
    if (deadline < started) deadline = UINT64_MAX;
    child = fork();
    if (child < 0) {
        (void)close(descriptors[0]);
        (void)close(descriptors[1]);
        return 67;
    }
    if (child == 0) child_run(descriptors[0], descriptors[1], argv[1]);
    (void)close(descriptors[1]);
    read_ok = read_observer(descriptors[0], deadline, observer, &observer_length);
    (void)close(descriptors[0]);
    if (read_ok == 0) {
        terminate_and_wait(child, &child_status);
        child_status = -1;
    } else if (!wait_for_exact_child_until(child, &child_status, deadline)) {
        terminate_and_wait(child, &child_status);
        child_status = -1;
    }
    if (!monotonic_ns(&finished)
        || child_status == -1
        || !WIFEXITED(child_status)
        || finished <= started) {
        return 68;
    }
    if (WEXITSTATUS(child_status) == 75) return 75;
    if (read_ok != 1 || WEXITSTATUS(child_status) != 0) return 68;
    if (observer_length > 0 && observer[observer_length - 1] == '\n') {
        --observer_length;
    }
    if (observer_length == 0) return 68;
    if (!write_envelope(argv[2], started, finished, observer, observer_length)) {
        return 69;
    }
    return 0;
}
