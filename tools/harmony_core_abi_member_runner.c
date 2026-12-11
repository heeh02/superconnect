#define _POSIX_C_SOURCE 200809L
#define _DARWIN_C_SOURCE 1

#include <dlfcn.h>
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>


#define OBSERVER_SYMBOL "sc_harmony_core_abi_observe_fd_v1"
#define RUN_CONTRACT "superconnect.mobile-core-abi-run-envelope"
#define MAX_OBSERVER_BYTES (64U * 1024U)
#ifndef RUN_TIMEOUT_NS
#define RUN_TIMEOUT_NS UINT64_C(15000000000)
#endif

typedef int (*ObserverFn)(int);

enum ChildStatus {
    CHILD_OK = 0,
    CHILD_DLOPEN_UNAVAILABLE = 80,
    CHILD_SYMBOL_MISSING = 81,
    CHILD_OBSERVER_FAILED = 82,
};

static int lowercase_nonce(const char* value) {
    size_t index;
    if (value == NULL || strlen(value) != 64) return 0;
    for (index = 0; index < 64; ++index) {
        const char current = value[index];
        if (!((current >= '0' && current <= '9') ||
              (current >= 'a' && current <= 'f'))) return 0;
    }
    return 1;
}

static int loader_environment_clean(void) {
    static const char* names[] = {
        "LD_PRELOAD", "LD_LIBRARY_PATH", "LD_AUDIT", "LD_DEBUG",
        "DYLD_INSERT_LIBRARIES", "DYLD_LIBRARY_PATH", "LIBPATH", "SHLIB_PATH",
    };
    size_t index;
    for (index = 0; index < sizeof(names) / sizeof(names[0]); ++index) {
        if (getenv(names[index]) != NULL) return 0;
    }
    return 1;
}

static int monotonic_ns(uint64_t* result) {
    struct timespec value;
    if (result == NULL || clock_gettime(CLOCK_MONOTONIC, &value) != 0 ||
        value.tv_sec < 0 || value.tv_nsec < 0) return 0;
    *result = (uint64_t)value.tv_sec * UINT64_C(1000000000) +
        (uint64_t)value.tv_nsec;
    return *result != 0;
}

static void assign_observer(void* symbol, ObserverFn* observer) {
    if (sizeof(symbol) == sizeof(*observer)) memcpy(observer, &symbol, sizeof(symbol));
}

static int run_child(const char* library_path, int output_fd) {
    int library_fd;
    struct stat status;
    char descriptor_path[64];
    void* library;
    void* symbol;
    ObserverFn observer = NULL;

    library_fd = open(library_path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW);
    if (library_fd < 0 || fstat(library_fd, &status) != 0 ||
        !S_ISREG(status.st_mode) || status.st_size < 1) {
        if (library_fd >= 0) (void)close(library_fd);
        return CHILD_DLOPEN_UNAVAILABLE;
    }
    if (snprintf(descriptor_path, sizeof(descriptor_path),
                 "/proc/self/fd/%d", library_fd) <= 0) {
        (void)close(library_fd);
        return CHILD_DLOPEN_UNAVAILABLE;
    }
    library = dlopen(descriptor_path, RTLD_NOW | RTLD_LOCAL);
    if (library == NULL) {
        (void)close(library_fd);
        return CHILD_DLOPEN_UNAVAILABLE;
    }
    symbol = dlsym(library, OBSERVER_SYMBOL);
    assign_observer(symbol, &observer);
    if (observer == NULL) {
        (void)dlclose(library);
        (void)close(library_fd);
        return CHILD_SYMBOL_MISSING;
    }
    if (observer(output_fd) != 0) {
        (void)dlclose(library);
        (void)close(library_fd);
        return CHILD_OBSERVER_FAILED;
    }
    if (dlclose(library) != 0 || close(library_fd) != 0) {
        return CHILD_OBSERVER_FAILED;
    }
    return CHILD_OK;
}

static int remaining_timeout_ms(uint64_t deadline) {
    uint64_t now;
    uint64_t remaining;
    if (!monotonic_ns(&now) || now >= deadline) return 0;
    remaining = deadline - now;
    if (remaining / UINT64_C(1000000) > INT32_MAX) return INT32_MAX;
    return (int)((remaining + UINT64_C(999999)) / UINT64_C(1000000));
}

static pid_t wait_exact_child(pid_t child, int* status) {
    pid_t result;
    do {
        result = waitpid(child, status, 0);
    } while (result < 0 && errno == EINTR);
    return result;
}

static void terminate_and_wait(pid_t child) {
    int status = 0;
    (void)kill(child, SIGKILL);
    (void)wait_exact_child(child, &status);
}

static int wait_child_until_deadline(
    pid_t child,
    uint64_t deadline,
    int* status
) {
    for (;;) {
        pid_t result = waitpid(child, status, WNOHANG);
        int timeout;
        int pause_ms;
        int paused;
        if (result == child) return 1;
        if (result < 0) {
            if (errno == EINTR) continue;
            return -1;
        }
        timeout = remaining_timeout_ms(deadline);
        if (timeout == 0) return 0;
        pause_ms = timeout > 10 ? 10 : timeout;
        do {
            paused = poll(NULL, 0, pause_ms);
        } while (paused < 0 && errno == EINTR);
        if (paused < 0) return -1;
    }
}

static int collect_child(
    pid_t child,
    int input_fd,
    uint64_t deadline,
    unsigned char* output,
    size_t* output_size
) {
    struct pollfd poll_fd = {input_fd, POLLIN | POLLHUP, 0};
    size_t used = 0;
    int child_status = 0;
    for (;;) {
        int timeout = remaining_timeout_ms(deadline);
        int ready;
        ssize_t count;
        if (timeout == 0) {
            terminate_and_wait(child);
            return 1;
        }
        ready = poll(&poll_fd, 1, timeout);
        if (ready < 0 && errno == EINTR) continue;
        if (ready <= 0) {
            terminate_and_wait(child);
            return 1;
        }
        count = read(input_fd, output + used, MAX_OBSERVER_BYTES + 1U - used);
        if (count < 0 && errno == EINTR) continue;
        if (count < 0) {
            terminate_and_wait(child);
            return 1;
        }
        if (count == 0) break;
        used += (size_t)count;
        if (used > MAX_OBSERVER_BYTES) {
            terminate_and_wait(child);
            return 1;
        }
    }
    {
        const int reaped = wait_child_until_deadline(child, deadline, &child_status);
        if (reaped == 0) {
            terminate_and_wait(child);
            return 1;
        }
        if (reaped < 0) {
            terminate_and_wait(child);
            return 1;
        }
    }
    if (!WIFEXITED(child_status)) return 1;
    if (WEXITSTATUS(child_status) == CHILD_DLOPEN_UNAVAILABLE) return 75;
    if (WEXITSTATUS(child_status) != CHILD_OK) return 1;
    *output_size = used;
    return 0;
}

int main(int argc, char** argv) {
    int pipes[2] = {-1, -1};
    pid_t child;
    uint64_t started;
    uint64_t finished;
    unsigned char observer[MAX_OBSERVER_BYTES + 1U];
    size_t observer_size = 0;
    int collected;

    if (argc != 3 || !lowercase_nonce(argv[2])) {
        (void)fprintf(stderr, "harmony_core_abi_runner_usage\n");
        return 64;
    }
    if (!loader_environment_clean()) {
        (void)fprintf(stderr, "harmony_core_abi_runner_loader_environment\n");
        return 75;
    }
    if (!monotonic_ns(&started) || pipe(pipes) != 0) {
        (void)fprintf(stderr, "harmony_core_abi_runner_runtime_unavailable\n");
        return 75;
    }
    child = fork();
    if (child < 0) {
        (void)close(pipes[0]);
        (void)close(pipes[1]);
        (void)fprintf(stderr, "harmony_core_abi_runner_fork_unavailable\n");
        return 75;
    }
    if (child == 0) {
        int status;
        (void)close(pipes[0]);
        status = run_child(argv[1], pipes[1]);
        (void)close(pipes[1]);
        _exit(status);
    }
    (void)close(pipes[1]);
    collected = collect_child(
        child, pipes[0], started + RUN_TIMEOUT_NS, observer, &observer_size);
    (void)close(pipes[0]);
    if (collected != 0) {
        (void)fprintf(
            stderr,
            collected == 75 ? "harmony_core_abi_runner_dlopen_unavailable\n"
                            : "harmony_core_abi_runner_observer_failed\n");
        return collected;
    }
    if (!monotonic_ns(&finished) || observer_size < 2 ||
        observer[0] != '{' || observer[observer_size - 1] != '\n') {
        (void)fprintf(stderr, "harmony_core_abi_runner_observer_invalid\n");
        return 1;
    }
    observer_size -= 1;
    if (printf(
            "{\"contract\":{\"name\":\"%s\",\"version\":1},"
            "\"nonce\":\"%s\",\"startedMonotonicNs\":%llu,"
            "\"finishedMonotonicNs\":%llu,\"observer\":",
            RUN_CONTRACT,
            argv[2],
            (unsigned long long)started,
            (unsigned long long)finished) < 0 ||
        fwrite(observer, 1, observer_size, stdout) != observer_size ||
        fputs("}\n", stdout) == EOF || fflush(stdout) != 0) {
        (void)fprintf(stderr, "harmony_core_abi_runner_output_failed\n");
        return 1;
    }
    return 0;
}
