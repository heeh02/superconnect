#include <unistd.h>

#if defined(SC_FIXTURE_CONSTRUCTOR_HANG)
__attribute__((constructor))
static void hang_during_load(void) {
    for (;;) pause();
}
#endif

__attribute__((visibility("default")))
int sc_android_core_abi_observe_fd_v1(int descriptor) {
#if defined(SC_FIXTURE_PARTIAL_OBSERVER_HANG)
    (void)write(descriptor, "{", 1);
    for (;;) pause();
#elif defined(SC_FIXTURE_CLOSE_WRITER_HANG)
    (void)write(descriptor, "{}", 2);
    (void)close(descriptor);
    for (;;) pause();
#else
    (void)descriptor;
    return 0;
#endif
}
