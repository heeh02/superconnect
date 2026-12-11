#ifdef _WIN32

#include "win/windows_core_abi_observer.hpp"

#include "superconnect_core_abi_observer_v1.h"
#include "win/core_abi_observer_command.hpp"

#include <fcntl.h>
#include <io.h>
#include <windows.h>
#include <shellapi.h>

#include <cstdio>
#include <cstdint>
#include <memory>
#include <optional>
#include <string>
#include <string_view>
#include <utility>
#include <vector>

namespace superconnect {
namespace {

constexpr int kMalformedObserverCommandExit = 64;
constexpr unsigned kTemporaryFileAttempts = 32;

struct TemporaryOutput {
    HANDLE handle = INVALID_HANDLE_VALUE;
    std::wstring path;
};

struct LocalArgumentsDeleter {
    void operator()(wchar_t** value) const noexcept {
        if (value != nullptr) LocalFree(value);
    }
};

TemporaryOutput create_temporary_output(std::wstring_view destination) {
    const DWORD processId = GetCurrentProcessId();
    const ULONGLONG tick = GetTickCount64();
    for (unsigned attempt = 0; attempt < kTemporaryFileAttempts; ++attempt) {
        std::wstring path(destination);
        path += L".superconnect-core-abi.tmp.";
        path += std::to_wstring(processId);
        path += L".";
        path += std::to_wstring(tick);
        path += L".";
        path += std::to_wstring(attempt);
        const HANDLE handle = CreateFileW(
            path.c_str(),
            GENERIC_WRITE,
            0,
            nullptr,
            CREATE_NEW,
            FILE_ATTRIBUTE_TEMPORARY,
            nullptr
        );
        if (handle != INVALID_HANDLE_VALUE) return {handle, std::move(path)};
        const DWORD error = GetLastError();
        if (error != ERROR_FILE_EXISTS && error != ERROR_ALREADY_EXISTS) break;
    }
    return {};
}

int write_observation_atomically(std::wstring_view destination) {
    const std::wstring finalPath(destination);
    auto temporary = create_temporary_output(finalPath);
    if (temporary.handle == INVALID_HANDLE_VALUE) {
        return SC_CORE_ABI_OBSERVER_IO_ERROR_V1;
    }
    const int descriptor = _open_osfhandle(
        reinterpret_cast<std::intptr_t>(temporary.handle),
        _O_BINARY | _O_WRONLY
    );
    if (descriptor == -1) {
        CloseHandle(temporary.handle);
        DeleteFileW(temporary.path.c_str());
        return SC_CORE_ABI_OBSERVER_IO_ERROR_V1;
    }
    temporary.handle = INVALID_HANDLE_VALUE;
    std::FILE* output = _fdopen(descriptor, "wb");
    if (output == nullptr) {
        _close(descriptor);
        DeleteFileW(temporary.path.c_str());
        return SC_CORE_ABI_OBSERVER_IO_ERROR_V1;
    }

    const ScCoreAbiObserverFunctionsV1 functions{
        &sc_core_abi_version_v1,
        &sc_core_abi_identity_v1,
        &sc_input_encode_v1,
        &sc_input_decode_v1,
        &sc_input_sequenced_encode_v1,
        &sc_input_sequenced_decode_v1,
    };
    int status = sc_core_abi_observer_write_json_v1(output, &functions);
    if (status == SC_CORE_ABI_OBSERVER_OK_V1 && std::fflush(output) != 0) {
        status = SC_CORE_ABI_OBSERVER_IO_ERROR_V1;
    }
    if (status == SC_CORE_ABI_OBSERVER_OK_V1 && _commit(_fileno(output)) != 0) {
        status = SC_CORE_ABI_OBSERVER_IO_ERROR_V1;
    }
    if (std::fclose(output) != 0 && status == SC_CORE_ABI_OBSERVER_OK_V1) {
        status = SC_CORE_ABI_OBSERVER_IO_ERROR_V1;
    }
    if (status != SC_CORE_ABI_OBSERVER_OK_V1) {
        DeleteFileW(temporary.path.c_str());
        return status;
    }
    if (!MoveFileExW(
            temporary.path.c_str(),
            finalPath.c_str(),
            MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH
        )) {
        DeleteFileW(temporary.path.c_str());
        return SC_CORE_ABI_OBSERVER_IO_ERROR_V1;
    }
    return SC_CORE_ABI_OBSERVER_OK_V1;
}

}  // namespace

std::optional<int> observe_core_abi_if_requested_v1() noexcept {
    try {
        int count = 0;
        std::unique_ptr<wchar_t*, LocalArgumentsDeleter> values(
            CommandLineToArgvW(GetCommandLineW(), &count)
        );
        if (!values || count < 1) return kMalformedObserverCommandExit;
        std::vector<std::wstring_view> arguments;
        arguments.reserve(static_cast<std::size_t>(count - 1));
        for (int index = 1; index < count; ++index) {
            arguments.emplace_back(values.get()[index]);
        }
        const auto command = parse_core_abi_observer_command(arguments);
        const std::wstring destination = command.kind == CoreAbiObserverCommandKind::observe
            ? std::wstring(command.output)
            : std::wstring();
        if (command.kind == CoreAbiObserverCommandKind::normal) return std::nullopt;
        if (command.kind == CoreAbiObserverCommandKind::malformed) {
            return kMalformedObserverCommandExit;
        }
        return write_observation_atomically(destination);
    } catch (...) {
        return kMalformedObserverCommandExit;
    }
}

}  // namespace superconnect

#endif
