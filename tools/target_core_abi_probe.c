#include "superconnect_core_abi_observer_v1.h"

#include <stddef.h>
#include <stdio.h>
#include <string.h>

#if defined(_WIN32)
#include <windows.h>
typedef HMODULE LibraryHandle;

static LibraryHandle open_library(const char* path) {
    return LoadLibraryA(path);
}

static void* load_symbol(LibraryHandle library, const char* name) {
    FARPROC function = GetProcAddress(library, name);
    void* pointer = NULL;
    memcpy(&pointer, &function, sizeof(pointer));
    return pointer;
}

static void close_library(LibraryHandle library) {
    (void)FreeLibrary(library);
}
#else
#include <dlfcn.h>
typedef void* LibraryHandle;

static LibraryHandle open_library(const char* path) {
    return dlopen(path, RTLD_NOW | RTLD_LOCAL);
}

static void* load_symbol(LibraryHandle library, const char* name) {
    return dlsym(library, name);
}

static void close_library(LibraryHandle library) {
    (void)dlclose(library);
}
#endif

static int assign_symbol(
    LibraryHandle library,
    const char* name,
    void* destination,
    size_t destination_size
) {
    void* symbol = load_symbol(library, name);
    if (symbol == NULL || destination_size != sizeof(symbol)) {
        (void)fprintf(stderr, "core_abi_probe_missing_symbol: %s\n", name);
        return 0;
    }
    memcpy(destination, &symbol, destination_size);
    return 1;
}

static int load_symbols(
    LibraryHandle library,
    ScCoreAbiObserverFunctionsV1* functions
) {
    memset(functions, 0, sizeof(*functions));
    return assign_symbol(
               library, "sc_core_abi_version_v1",
               &functions->abi_version, sizeof(functions->abi_version))
        && assign_symbol(
               library, "sc_core_abi_identity_v1",
               &functions->abi_identity, sizeof(functions->abi_identity))
        && assign_symbol(
               library, "sc_input_encode_v1",
               &functions->input_encode, sizeof(functions->input_encode))
        && assign_symbol(
               library, "sc_input_decode_v1",
               &functions->input_decode, sizeof(functions->input_decode))
        && assign_symbol(
               library, "sc_input_sequenced_encode_v1",
               &functions->sequenced_encode, sizeof(functions->sequenced_encode))
        && assign_symbol(
               library, "sc_input_sequenced_decode_v1",
               &functions->sequenced_decode, sizeof(functions->sequenced_decode));
}

int main(int argc, char** argv) {
    LibraryHandle library;
    ScCoreAbiObserverFunctionsV1 functions;
    int observer_status;

    if (argc != 2) {
        (void)fprintf(stderr, "usage: target_core_abi_probe <dynamic-library>\n");
        return 64;
    }
    library = open_library(argv[1]);
    if (library == NULL) {
        (void)fprintf(stderr, "core_abi_probe_library_open_failed\n");
        return 66;
    }
    if (!load_symbols(library, &functions)) {
        close_library(library);
        return 67;
    }

    observer_status = sc_core_abi_observer_write_json_v1(stdout, &functions);
    close_library(library);
    if (observer_status != SC_CORE_ABI_OBSERVER_OK_V1) {
        (void)fprintf(
            stderr, "core_abi_probe_observer_failed: %d\n", observer_status);
        return 68;
    }
    return 0;
}
