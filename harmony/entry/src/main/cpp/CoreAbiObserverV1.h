#pragma once

#if defined(__GNUC__)
#define SC_HARMONY_CORE_ABI_OBSERVER_EXPORT __attribute__((visibility("default")))
#else
#define SC_HARMONY_CORE_ABI_OBSERVER_EXPORT
#endif
#ifdef __cplusplus
extern "C" {
#endif

/*
 * Write one shared canonical Core ABI observation to a caller-owned descriptor.
 * The implementation duplicates the descriptor and never closes the caller's fd.
 */
SC_HARMONY_CORE_ABI_OBSERVER_EXPORT
int sc_harmony_core_abi_observe_fd_v1(int output_fd);

#ifdef __cplusplus
}
#endif
