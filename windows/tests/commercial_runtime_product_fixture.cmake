cmake_minimum_required(VERSION 3.24)

if(NOT DEFINED SUPERCONNECT_WINDOWS_SOURCE_DIR)
    message(FATAL_ERROR "windows_commercial_runtime_fixture_missing_source")
endif()

file(READ "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/CMakeLists.txt" cmake_source)
set(runtime_files
    "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/win/windows_commercial_runtime.cpp"
    "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/win/windows_commercial_runtime.hpp"
    "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/win/windows_commercial_runtime_composition.cpp"
    "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/win/windows_commercial_runtime_json.cpp"
    "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/win/windows_commercial_runtime_platform.cpp"
    "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/win/windows_commercial_device_proof_platform.cpp"
    "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/win/windows_commercial_account_deletion.cpp"
    "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/win/windows_commercial_account_deletion.hpp"
    "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/win/windows_commercial_composition.cpp"
    "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/win/windows_activation_view_native.cpp"
    "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/win/receiver_main.cpp")
set(product_source "")
foreach(source IN LISTS runtime_files)
    if(NOT EXISTS "${source}")
        message(FATAL_ERROR "windows_commercial_runtime_product_missing:${source}")
    endif()
    file(READ "${source}" contents)
    string(APPEND product_source "\n${contents}")
endforeach()

set(missing "")
foreach(required IN ITEMS
        "SUPERCONNECT_WINDOWS_COMMERCIAL_RUNTIME_SDK_LIBRARY_PATH"
        "SUPERCONNECT_WINDOWS_COMMERCIAL_RUNTIME_SDK_SOURCE_REVISION"
        "bb1960fb3957d746f0e23bb2b319c82bcb66b344"
        "a654210bef26e278a5983471de4445487756d58f625e8f5b9d22039647d08cb2"
        "commercial_sdk_ffi"
        "commercial-runtime-config.json"
        "commercial-runtime-trust-config.json"
        "install(FILES"
        "DESTINATION . RENAME commercial-runtime-config.json"
        "DESTINATION . RENAME commercial-runtime-trust-config.json"
        "sc_commercial_client_create_v1"
        "sc_commercial_client_perform_v1"
        "sc_commercial_device_proof_signing_message_v1"
        "sc_commercial_client_accept_device_proof_v1"
        "*sdkVersion != \"1.0.0\""
        "*sdkVersion != \"1.1.0\""
        "bool WindowsCommercialComposition::manage_account()"
        "WindowsCommercialRuntimeCommand::manageAccount"
        "managementRuntime_ = std::make_unique<WindowsCommercialRuntime>"
        "std::make_shared<WindowsCommercialRuntimeDeviceOwner>"
        "*runtimeConfiguration.trust, sharedDevice"
        "host.loadDevice = [deviceOwner]"
        "managementRuntime_->foreground_returned()"
        "open(managementRuntime_.get())"
        "kWindowsAccountManagementLabel"
        "commercial.manage_account()"
        "WindowsCommercialRuntimeAccountOwner"
        "runtimeAccountOwner_.accept_grant("
        "runtimeAccountOwner_.complete_account_deletion("
        "std::function<void()> accountDeleted"
        "is_account_deleted_completion(outcome, command)"
        "*access.safeReasonCode == \"account_deleted\""
        "runtime_->disable()"
        "commercial_runtime_foreground_returned"
        "WM_ACTIVATEAPP"
        "windows_platform_sign_commercial_runtime_message"
        "windows_commercial_runtime_token_has_key_id"
        "screen_cast"
        "windows_commercial_access().accept_signed_grant")
    string(FIND "${cmake_source}\n${product_source}" "${required}" offset)
    if(offset EQUAL -1)
        list(APPEND missing "${required}")
    endif()
endforeach()

if(missing)
    list(JOIN missing "," missing_text)
    message(FATAL_ERROR "windows_commercial_runtime_product_red:${missing_text}")
endif()

string(FIND "${product_source}" "if (is_account_deleted_completion(outcome, command))"
    account_deleted_index)
string(FIND "${product_source}" "if (outcome.state == \"revoked\""
    generic_revoked_index)
if(account_deleted_index EQUAL -1 OR generic_revoked_index EQUAL -1
   OR account_deleted_index GREATER generic_revoked_index)
    message(FATAL_ERROR "windows_commercial_runtime_account_deleted_order_missing")
endif()

foreach(forbidden IN ITEMS
        "SUPERCONNECT_WINDOWS_COMMERCIAL_RUNTIME_LIBRARY_SHA256"
        "windows_commercial_runtime_sdk_library_pin_mismatch"
        "add_custom_command(TARGET superconnect_windows_standard POST_BUILD"
        "copy_if_different"
        "$<TARGET_FILE_DIR:superconnect_windows_standard>/commercial-runtime-config.json"
        "$<TARGET_FILE_DIR:superconnect_windows_standard>/commercial-runtime-trust-config.json")
    string(FIND "${cmake_source}\n${product_source}" "${forbidden}" offset)
    if(NOT offset EQUAL -1)
        message(FATAL_ERROR "windows_commercial_runtime_artifact_hash_became_source_policy")
    endif()
endforeach()

message(STATUS "ok: Windows product selects and consumes the pinned Commercial Runtime SDK")
