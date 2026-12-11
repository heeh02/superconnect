#include "superconnect_core_abi_observer_v1.h"

#include <stdio.h>
#include <unistd.h>

#include "CoreAbiObserverV1.h"

namespace {
enum ObserverFdStatus {
    kObserverFdOk = 0,
    kObserverFdInvalid = 64,
    kObserverFdDuplicateFailed = 65,
    kObserverFdStreamFailed = 66,
    kObserverFdObservationFailed = 67,
    kObserverFdFlushFailed = 68,
    kObserverFdCloseFailed = 69,
};
}
extern "C" int sc_harmony_core_abi_observe_fd_v1(int output_fd) {
    if (output_fd < 0) return kObserverFdInvalid;
    const int owned_fd = dup(output_fd);
    if (owned_fd < 0) return kObserverFdDuplicateFailed;
    FILE* output = fdopen(owned_fd, "w");
    if (output == nullptr) {
        (void)close(owned_fd);
        return kObserverFdStreamFailed;
    }

    const ScCoreAbiObserverFunctionsV1 functions = {
        sc_core_abi_version_v1,
        sc_core_abi_identity_v1,
        sc_input_encode_v1,
        sc_input_decode_v1,
        sc_input_sequenced_encode_v1,
        sc_input_sequenced_decode_v1,
    };
    const int observer_status =
        sc_core_abi_observer_write_json_v1(output, &functions);
    const int flush_status = fflush(output);
    const int close_status = fclose(output);
    if (observer_status != SC_CORE_ABI_OBSERVER_OK_V1) {
        return kObserverFdObservationFailed;
    }
    if (flush_status != 0) return kObserverFdFlushFailed;
    if (close_status != 0) return kObserverFdCloseFailed;
    return kObserverFdOk;
}
