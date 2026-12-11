cmake_minimum_required(VERSION 3.24)
project(superconnect_windows LANGUAGES CXX)

set(CMAKE_CXX_STANDARD 20)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_CXX_EXTENSIONS OFF)

if(WIN32)
    set(SUPERCONNECT_WINDOWS_PRODUCT_DEFAULT ON)
else()
    set(SUPERCONNECT_WINDOWS_PRODUCT_DEFAULT OFF)
endif()
option(SUPERCONNECT_BUILD_WINDOWS_PRODUCT
    "Build the real Windows Standard GUI product (requires the Rust core)"
    ${SUPERCONNECT_WINDOWS_PRODUCT_DEFAULT})
option(SUPERCONNECT_BUILD_WINDOWS_G1_MAC_PEER_INTERNAL
    "Build the private opt-in Windows G1 Mac-peer internal test executable"
    OFF)
option(SUPERCONNECT_BUILD_WINDOWS_LINUX_DEVELOPMENT_INTERNAL "Build private opt-in Windows-Linux development executable" OFF)
unset(SUPERCONNECT_WINDOWS_PRODUCT_DEFAULT)

set(SUPERCONNECT_WINDOWS_COMMERCIAL_RUNTIME_SDK_LIBRARY_PATH "" CACHE FILEPATH
    "Pinned commercial_sdk_ffi.lib for the Windows Direct Runtime composition")
set(SUPERCONNECT_WINDOWS_COMMERCIAL_RUNTIME_SDK_INCLUDE_PATH "" CACHE PATH
    "Directory containing the pinned commercial_sdk.h")
set(SUPERCONNECT_WINDOWS_COMMERCIAL_RUNTIME_SDK_SOURCE_REVISION "" CACHE STRING
    "Pinned CommercialPlatform source revision used to build the SDK package")
set(SUPERCONNECT_WINDOWS_COMMERCIAL_RUNTIME_CONFIG_PATH "" CACHE FILEPATH
    "Optional operator commercial-runtime-config.json to package beside the EXE")
set(SUPERCONNECT_WINDOWS_COMMERCIAL_RUNTIME_TRUST_CONFIG_PATH "" CACHE FILEPATH
    "Optional trusted commercial-runtime-trust-config.json to package beside the EXE")
set(SUPERCONNECT_WINDOWS_COMMERCIAL_RUNTIME_SDK_ENABLED OFF)
if(SUPERCONNECT_WINDOWS_COMMERCIAL_RUNTIME_SDK_LIBRARY_PATH
   OR SUPERCONNECT_WINDOWS_COMMERCIAL_RUNTIME_SDK_INCLUDE_PATH)
    if(NOT WIN32 OR NOT MSVC OR NOT SUPERCONNECT_BUILD_WINDOWS_PRODUCT)
        message(FATAL_ERROR "windows_commercial_runtime_sdk_requires_msvc_product")
    endif()
    if(NOT EXISTS "${SUPERCONNECT_WINDOWS_COMMERCIAL_RUNTIME_SDK_LIBRARY_PATH}"
       OR NOT EXISTS "${SUPERCONNECT_WINDOWS_COMMERCIAL_RUNTIME_SDK_INCLUDE_PATH}/commercial_sdk.h")
        message(FATAL_ERROR "windows_commercial_runtime_sdk_package_incomplete")
    endif()
    file(SHA256
        "${SUPERCONNECT_WINDOWS_COMMERCIAL_RUNTIME_SDK_INCLUDE_PATH}/commercial_sdk.h"
        SUPERCONNECT_WINDOWS_COMMERCIAL_RUNTIME_HEADER_SHA256)
    if(NOT SUPERCONNECT_WINDOWS_COMMERCIAL_RUNTIME_HEADER_SHA256 STREQUAL
       "a654210bef26e278a5983471de4445487756d58f625e8f5b9d22039647d08cb2")
        message(FATAL_ERROR "windows_commercial_runtime_sdk_header_pin_mismatch")
    endif()
    if(NOT SUPERCONNECT_WINDOWS_COMMERCIAL_RUNTIME_SDK_SOURCE_REVISION STREQUAL
       "bb1960fb3957d746f0e23bb2b319c82bcb66b344")
        message(FATAL_ERROR "windows_commercial_runtime_sdk_source_revision_mismatch")
    endif()
    add_library(commercial_sdk_ffi STATIC IMPORTED GLOBAL)
    set_target_properties(commercial_sdk_ffi PROPERTIES
        IMPORTED_LOCATION "${SUPERCONNECT_WINDOWS_COMMERCIAL_RUNTIME_SDK_LIBRARY_PATH}"
        INTERFACE_INCLUDE_DIRECTORIES
            "${SUPERCONNECT_WINDOWS_COMMERCIAL_RUNTIME_SDK_INCLUDE_PATH}")
    target_link_libraries(commercial_sdk_ffi INTERFACE
        bcrypt crypt32 ntdll userenv ws2_32)
    set(SUPERCONNECT_WINDOWS_COMMERCIAL_RUNTIME_SDK_ENABLED ON)
endif()
if(SUPERCONNECT_WINDOWS_COMMERCIAL_RUNTIME_CONFIG_PATH
   OR SUPERCONNECT_WINDOWS_COMMERCIAL_RUNTIME_TRUST_CONFIG_PATH)
    if(NOT SUPERCONNECT_WINDOWS_COMMERCIAL_RUNTIME_CONFIG_PATH
       OR NOT SUPERCONNECT_WINDOWS_COMMERCIAL_RUNTIME_TRUST_CONFIG_PATH
       OR NOT EXISTS "${SUPERCONNECT_WINDOWS_COMMERCIAL_RUNTIME_CONFIG_PATH}"
       OR NOT EXISTS "${SUPERCONNECT_WINDOWS_COMMERCIAL_RUNTIME_TRUST_CONFIG_PATH}"
       OR NOT SUPERCONNECT_WINDOWS_COMMERCIAL_RUNTIME_SDK_ENABLED)
        message(FATAL_ERROR "windows_commercial_runtime_packaging_inputs_incomplete")
    endif()
endif()

if(DEFINED SUPERCONNECT_ENABLE_RUST_CORE AND NOT SUPERCONNECT_ENABLE_RUST_CORE)
    if(SUPERCONNECT_BUILD_WINDOWS_PRODUCT)
        set(rust_required_error windows_product_requires_rust_core)
    else()
        set(rust_required_error windows_rust_core_required)
    endif()
    message(FATAL_ERROR "${rust_required_error}: all Windows configurations require the canonical Rust core")
endif()
if(SUPERCONNECT_BUILD_WINDOWS_PRODUCT AND NOT WIN32)
    message(FATAL_ERROR
        "windows_product_requires_windows_host: disable SUPERCONNECT_BUILD_WINDOWS_PRODUCT for host compatibility tests")
endif()
if(SUPERCONNECT_BUILD_WINDOWS_G1_MAC_PEER_INTERNAL
   AND NOT SUPERCONNECT_BUILD_WINDOWS_PRODUCT)
    message(FATAL_ERROR
        "windows_g1_mac_peer_internal_requires_windows_product_graph")
endif()
if(SUPERCONNECT_BUILD_WINDOWS_LINUX_DEVELOPMENT_INTERNAL
   AND NOT SUPERCONNECT_BUILD_WINDOWS_PRODUCT)
    message(FATAL_ERROR
        "windows_linux_development_internal_requires_windows_product_graph")
endif()

if(NOT CMAKE_SIZEOF_VOID_P EQUAL 8)
    message(FATAL_ERROR "Superconnect Core v1 ffi-release supports 64-bit targets only")
endif()
set(SUPERCONNECT_RUST_TOOLCHAIN_MANIFEST
    "${CMAKE_CURRENT_SOURCE_DIR}/../rust-toolchain.toml")
set(SUPERCONNECT_TOOLCHAIN_LOCK
    "${CMAKE_CURRENT_SOURCE_DIR}/../release/TOOLCHAINS.lock.json")
if(NOT EXISTS "${SUPERCONNECT_RUST_TOOLCHAIN_MANIFEST}")
    message(FATAL_ERROR
        "windows_rust_toolchain_manifest_missing: ${SUPERCONNECT_RUST_TOOLCHAIN_MANIFEST}")
endif()
if(NOT EXISTS "${SUPERCONNECT_TOOLCHAIN_LOCK}")
    message(FATAL_ERROR
        "windows_toolchain_lock_missing: ${SUPERCONNECT_TOOLCHAIN_LOCK}")
endif()
file(STRINGS "${SUPERCONNECT_RUST_TOOLCHAIN_MANIFEST}"
    SUPERCONNECT_RUST_TOOLCHAIN_LINES
    REGEX "^[ \t]*channel[ \t]*=[ \t]*\"[0-9]+\\.[0-9]+\\.[0-9]+\"[ \t]*$")
list(LENGTH SUPERCONNECT_RUST_TOOLCHAIN_LINES SUPERCONNECT_RUST_TOOLCHAIN_LINE_COUNT)
if(NOT SUPERCONNECT_RUST_TOOLCHAIN_LINE_COUNT EQUAL 1)
    message(FATAL_ERROR "windows_rust_toolchain_manifest_invalid")
endif()
list(GET SUPERCONNECT_RUST_TOOLCHAIN_LINES 0 SUPERCONNECT_RUST_TOOLCHAIN_LINE)
string(REGEX REPLACE
    "^[ \t]*channel[ \t]*=[ \t]*\"([0-9]+\\.[0-9]+\\.[0-9]+)\"[ \t]*$"
    "\\1" SUPERCONNECT_RUST_TOOLCHAIN_VERSION "${SUPERCONNECT_RUST_TOOLCHAIN_LINE}")

find_program(RUSTUP_EXECUTABLE rustup)
if(NOT RUSTUP_EXECUTABLE)
    message(FATAL_ERROR
        "windows_rustup_required_for_pinned_toolchain: ${SUPERCONNECT_RUST_TOOLCHAIN_VERSION}")
endif()
foreach(SUPERCONNECT_RUST_TOOL IN ITEMS cargo rustc rustdoc)
    string(TOUPPER "${SUPERCONNECT_RUST_TOOL}" SUPERCONNECT_RUST_TOOL_UPPER)
    execute_process(
        COMMAND "${RUSTUP_EXECUTABLE}" which --toolchain
            "${SUPERCONNECT_RUST_TOOLCHAIN_VERSION}" "${SUPERCONNECT_RUST_TOOL}"
        OUTPUT_VARIABLE SUPERCONNECT_${SUPERCONNECT_RUST_TOOL_UPPER}_EXECUTABLE
        OUTPUT_STRIP_TRAILING_WHITESPACE
        RESULT_VARIABLE SUPERCONNECT_${SUPERCONNECT_RUST_TOOL_UPPER}_RESULT
    )
    if(NOT SUPERCONNECT_${SUPERCONNECT_RUST_TOOL_UPPER}_RESULT EQUAL 0
       OR NOT EXISTS "${SUPERCONNECT_${SUPERCONNECT_RUST_TOOL_UPPER}_EXECUTABLE}")
        message(FATAL_ERROR
            "windows_pinned_rust_tool_missing: ${SUPERCONNECT_RUST_TOOLCHAIN_VERSION}:${SUPERCONNECT_RUST_TOOL}")
    endif()
endforeach()
# Some package-manager rustup shims do not prepend the selected toolchain
# directory for cargo's child processes. Pin the compiler executables explicitly.
set(SUPERCONNECT_CARGO_COMMAND
    "${CMAKE_COMMAND};-E;env"
    "RUSTC=${SUPERCONNECT_RUSTC_EXECUTABLE}"
    "RUSTDOC=${SUPERCONNECT_RUSTDOC_EXECUTABLE}"
    "${SUPERCONNECT_CARGO_EXECUTABLE}")

if(SUPERCONNECT_CARGO_COMMAND)
    set(SUPERCONNECT_RUST_MANIFEST "${CMAKE_CURRENT_SOURCE_DIR}/../core/Cargo.toml")
    set(SUPERCONNECT_RUST_TARGET_DIR "${CMAKE_CURRENT_BINARY_DIR}/rust-target")
    file(GLOB_RECURSE SUPERCONNECT_RUST_SOURCES CONFIGURE_DEPENDS
        "${CMAKE_CURRENT_SOURCE_DIR}/../core/src/*.rs"
        "${CMAKE_CURRENT_SOURCE_DIR}/../core/include/*.h"
    )
    if(WIN32)
        if(CMAKE_GENERATOR_PLATFORM STREQUAL "ARM64"
           OR CMAKE_SYSTEM_PROCESSOR MATCHES "^(ARM64|aarch64)$")
            set(SUPERCONNECT_RUST_TARGET "aarch64-pc-windows-msvc")
        else()
            set(SUPERCONNECT_RUST_TARGET "x86_64-pc-windows-msvc")
        endif()
        set(SUPERCONNECT_RUST_TARGET_ARGUMENTS --target "${SUPERCONNECT_RUST_TARGET}")
        set(SUPERCONNECT_RUST_LIBRARY
            "${SUPERCONNECT_RUST_TARGET_DIR}/${SUPERCONNECT_RUST_TARGET}/ffi-release/superconnect_core.lib")
    else()
        set(SUPERCONNECT_RUST_TARGET_ARGUMENTS)
        set(SUPERCONNECT_RUST_LIBRARY
            "${SUPERCONNECT_RUST_TARGET_DIR}/ffi-release/libsuperconnect_core.a")
    endif()
    add_custom_command(
        OUTPUT "${SUPERCONNECT_RUST_LIBRARY}"
        COMMAND ${SUPERCONNECT_CARGO_COMMAND} build
            --locked
            --manifest-path "${SUPERCONNECT_RUST_MANIFEST}"
            --profile ffi-release
            --target-dir "${SUPERCONNECT_RUST_TARGET_DIR}"
            ${SUPERCONNECT_RUST_TARGET_ARGUMENTS}
        DEPENDS
            "${SUPERCONNECT_RUST_MANIFEST}"
            "${CMAKE_CURRENT_SOURCE_DIR}/../core/Cargo.lock"
            "${SUPERCONNECT_RUST_TOOLCHAIN_MANIFEST}"
            "${SUPERCONNECT_TOOLCHAIN_LOCK}"
            ${SUPERCONNECT_RUST_SOURCES}
        WORKING_DIRECTORY "${CMAKE_CURRENT_SOURCE_DIR}"
        COMMENT "Building Superconnect Rust protocol/input core"
        VERBATIM
    )
    add_custom_target(superconnect_core_build
        DEPENDS "${SUPERCONNECT_RUST_LIBRARY}")
    add_library(superconnect_core STATIC IMPORTED GLOBAL)
    set_target_properties(superconnect_core PROPERTIES
        IMPORTED_LOCATION "${SUPERCONNECT_RUST_LIBRARY}")
    if(WIN32)
        # Rust staticlibs do not embed their Windows import libraries. Keep the
        # canonical archive target responsible for propagating every native
        # dependency to protocol tests and product executables alike.
        target_link_libraries(superconnect_core INTERFACE
            ntdll
            userenv
            ws2_32
        )
    endif()
    add_dependencies(superconnect_core superconnect_core_build)

    set(SUPERCONNECT_TRANSPORT_MANIFEST
        "${CMAKE_CURRENT_SOURCE_DIR}/../transport/Cargo.toml")
    set(SUPERCONNECT_TRANSPORT_TARGET_DIR
        "${CMAKE_CURRENT_BINARY_DIR}/transport-rust-target")
    file(GLOB_RECURSE SUPERCONNECT_TRANSPORT_SOURCES CONFIGURE_DEPENDS
        "${CMAKE_CURRENT_SOURCE_DIR}/../transport/src/*.rs"
        "${CMAKE_CURRENT_SOURCE_DIR}/../transport/include/*.h")
    if(WIN32)
        set(SUPERCONNECT_TRANSPORT_LIBRARY
            "${SUPERCONNECT_TRANSPORT_TARGET_DIR}/${SUPERCONNECT_RUST_TARGET}/release/superconnect_transport.lib")
    else()
        set(SUPERCONNECT_TRANSPORT_LIBRARY
            "${SUPERCONNECT_TRANSPORT_TARGET_DIR}/release/libsuperconnect_transport.a")
    endif()
    add_custom_command(
        OUTPUT "${SUPERCONNECT_TRANSPORT_LIBRARY}"
        COMMAND ${SUPERCONNECT_CARGO_COMMAND} build --locked --release
            --manifest-path "${SUPERCONNECT_TRANSPORT_MANIFEST}"
            --target-dir "${SUPERCONNECT_TRANSPORT_TARGET_DIR}"
            ${SUPERCONNECT_RUST_TARGET_ARGUMENTS}
        DEPENDS
            "${SUPERCONNECT_TRANSPORT_MANIFEST}"
            "${CMAKE_CURRENT_SOURCE_DIR}/../transport/Cargo.lock"
            "${SUPERCONNECT_RUST_TOOLCHAIN_MANIFEST}"
            "${SUPERCONNECT_TOOLCHAIN_LOCK}"
            ${SUPERCONNECT_TRANSPORT_SOURCES}
        WORKING_DIRECTORY "${CMAKE_CURRENT_SOURCE_DIR}"
        COMMENT "Building Superconnect shared TCP transport"
        VERBATIM)
    add_custom_target(superconnect_transport_build
        DEPENDS "${SUPERCONNECT_TRANSPORT_LIBRARY}")
    add_library(superconnect_transport STATIC IMPORTED GLOBAL)
    set_target_properties(superconnect_transport PROPERTIES
        IMPORTED_LOCATION "${SUPERCONNECT_TRANSPORT_LIBRARY}"
        INTERFACE_INCLUDE_DIRECTORIES "${CMAKE_CURRENT_SOURCE_DIR}/../transport/include")
    if(WIN32)
        target_link_libraries(superconnect_transport INTERFACE ntdll userenv ws2_32)
    endif()
    add_dependencies(superconnect_transport superconnect_transport_build)

    set(SUPERCONNECT_COMMERCIAL_MANIFEST
        "${CMAKE_CURRENT_SOURCE_DIR}/../commercial/rust/Cargo.toml")
    set(SUPERCONNECT_COMMERCIAL_TARGET_DIR
        "${CMAKE_CURRENT_BINARY_DIR}/commercial-rust-target")
    file(GLOB_RECURSE SUPERCONNECT_COMMERCIAL_SOURCES CONFIGURE_DEPENDS
        "${CMAKE_CURRENT_SOURCE_DIR}/../commercial/rust/src/*.rs"
        "${CMAKE_CURRENT_SOURCE_DIR}/../commercial/include/*.h")
    if(WIN32)
        set(SUPERCONNECT_COMMERCIAL_LIBRARY
            "${SUPERCONNECT_COMMERCIAL_TARGET_DIR}/${SUPERCONNECT_RUST_TARGET}/ffi-release/superconnect_commercial.lib")
    else()
        set(SUPERCONNECT_COMMERCIAL_LIBRARY
            "${SUPERCONNECT_COMMERCIAL_TARGET_DIR}/ffi-release/libsuperconnect_commercial.a")
    endif()
    add_custom_command(
        OUTPUT "${SUPERCONNECT_COMMERCIAL_LIBRARY}"
        COMMAND ${SUPERCONNECT_CARGO_COMMAND} build --locked
            --manifest-path "${SUPERCONNECT_COMMERCIAL_MANIFEST}"
            --profile ffi-release
            --target-dir "${SUPERCONNECT_COMMERCIAL_TARGET_DIR}"
            ${SUPERCONNECT_RUST_TARGET_ARGUMENTS}
        DEPENDS
            "${SUPERCONNECT_COMMERCIAL_MANIFEST}"
            "${CMAKE_CURRENT_SOURCE_DIR}/../commercial/rust/Cargo.lock"
            ${SUPERCONNECT_COMMERCIAL_SOURCES}
        WORKING_DIRECTORY "${CMAKE_CURRENT_SOURCE_DIR}"
        COMMENT "Building Superconnect commercial grant verifier"
        VERBATIM)
    add_custom_target(superconnect_commercial_build
        DEPENDS "${SUPERCONNECT_COMMERCIAL_LIBRARY}")
    add_library(superconnect_commercial STATIC IMPORTED GLOBAL)
    set_target_properties(superconnect_commercial PROPERTIES
        IMPORTED_LOCATION "${SUPERCONNECT_COMMERCIAL_LIBRARY}"
        INTERFACE_INCLUDE_DIRECTORIES "${CMAKE_CURRENT_SOURCE_DIR}/../commercial/include")
    if(WIN32)
        target_link_libraries(superconnect_commercial INTERFACE
            ntdll userenv ws2_32 bcrypt)
    endif()
    add_dependencies(superconnect_commercial superconnect_commercial_build)
elseif(SUPERCONNECT_BUILD_WINDOWS_PRODUCT)
    message(FATAL_ERROR
        "windows_product_requires_rust_core: neither cargo nor rustup was found")
else()
    message(FATAL_ERROR
        "windows_rust_core_required: neither cargo nor rustup was found")
endif()

add_library(superconnect_windows_core
    src/core/receiver_media_recovery.cpp
    src/core/receiver_session.cpp
    src/core/receiver_session_artifacts.cpp
    src/core/receiver_session_effects.cpp
    src/core/receiver_session_error_wire.cpp
    src/core/receiver_session_handshake_timer.cpp
    src/core/receiver_session_ingress.cpp
    src/core/receiver_staged_ingress.cpp
    src/core/source_session.cpp
    src/core/source_session_auth.cpp
    src/core/source_session_capability.cpp
    src/core/source_session_ingress.cpp
    src/core/source_session_media.cpp
)
target_include_directories(superconnect_windows_core PUBLIC src)
target_compile_features(superconnect_windows_core PUBLIC cxx_std_20)
target_sources(superconnect_windows_core PRIVATE
    src/core/capability_intent_v2_ffi_adapter.cpp
    src/core/frame_codec.cpp
    src/core/input_codec.cpp
    src/core/received_video_access_unit.cpp
    src/core/rust_auth_v1.cpp
    src/core/rust_admission.cpp
    src/core/rust_capability.cpp
    src/core/rust_input_ownership.cpp
    src/core/rust_listener_lifecycle.cpp
    src/core/rust_media_ledger.cpp
    src/core/rust_receiver_presentation.cpp
    src/core/rust_receiver_progress.cpp
    src/core/rust_connection_recovery.cpp
    src/core/rust_secure_connection.cpp
    src/core/rust_session.cpp
    src/core/rust_source_lifecycle.cpp
    src/core/receiver_session_capability.cpp
    src/core/receiver_session_capability_intent_v2.cpp
    src/input/input_ownership_driver.cpp
    src/listener/listener_lifecycle_driver.cpp
    src/media/receiver_progress_driver.cpp
    src/media/receiver_progress_feedback.cpp
)
target_include_directories(superconnect_windows_core PUBLIC ../core/include)
target_compile_definitions(superconnect_windows_core
    PUBLIC SUPERCONNECT_HAS_RUST_ADMISSION=1 SUPERCONNECT_HAS_RUST_AUTH_V1=1
           SUPERCONNECT_HAS_RUST_CAPABILITY=1 SUPERCONNECT_HAS_RUST_INPUT_OWNERSHIP=1
           SUPERCONNECT_HAS_RUST_LISTENER_LIFECYCLE=1 SUPERCONNECT_HAS_RUST_SESSION=1
           SUPERCONNECT_HAS_RUST_SECURE_CONNECTION=1
           SUPERCONNECT_HAS_RUST_RECEIVER_PROGRESS=1
           SUPERCONNECT_HAS_RUST_RECEIVER_PRESENTATION=1
)
target_link_libraries(superconnect_windows_core PUBLIC superconnect_core)

if(MSVC)
    target_compile_options(superconnect_windows_core PRIVATE /W4 /permissive-)
else()
    target_compile_options(superconnect_windows_core PRIVATE -Wall -Wextra -Wpedantic)
endif()

add_library(superconnect_windows_presentation
    src/presentation/receiver_content_geometry.cpp
    src/presentation/receiver_layout.cpp
    src/presentation/receiver_presentation.cpp
    src/presentation/receiver_session_inspector.cpp
    src/win/windows_activation_view.cpp
    src/win/windows_gui_projection.cpp
    src/win/windows_input_presentation.cpp
)
target_include_directories(superconnect_windows_presentation PUBLIC src ../core/include)
target_compile_features(superconnect_windows_presentation PUBLIC cxx_std_20)
if(MSVC)
    target_compile_options(superconnect_windows_presentation PRIVATE /W4 /permissive- /utf-8)
else()
    target_compile_options(superconnect_windows_presentation PRIVATE
        -Wall -Wextra -Wpedantic -Werror)
endif()

enable_testing()

add_executable(superconnect_windows_staged_ingress_tests
    tests/staged_ingress_tests.cpp
    src/core/receiver_staged_ingress.cpp)
target_include_directories(superconnect_windows_staged_ingress_tests PRIVATE
    src ../core/include)
target_compile_features(superconnect_windows_staged_ingress_tests PRIVATE cxx_std_20)
if(MSVC)
    target_compile_options(superconnect_windows_staged_ingress_tests PRIVATE /W4 /permissive-)
else()
    target_compile_options(superconnect_windows_staged_ingress_tests PRIVATE
        -Wall -Wextra -Wpedantic -Werror)
endif()
add_test(NAME superconnect_windows_staged_ingress_tests
    COMMAND superconnect_windows_staged_ingress_tests)

add_executable(superconnect_windows_source_endpoint_text_tests
    tests/windows_source_endpoint_text_tests.cpp
    src/win/windows_source_endpoint_text.cpp)
target_include_directories(superconnect_windows_source_endpoint_text_tests PRIVATE src)
target_compile_features(superconnect_windows_source_endpoint_text_tests PRIVATE cxx_std_20)
if(WIN32)
    target_link_libraries(superconnect_windows_source_endpoint_text_tests PRIVATE ws2_32)
endif()
if(MSVC)
    target_compile_options(superconnect_windows_source_endpoint_text_tests PRIVATE /W4 /permissive- /utf-8)
else()
    target_compile_options(superconnect_windows_source_endpoint_text_tests PRIVATE
        -Wall -Wextra -Wpedantic -Werror)
endif()
add_test(NAME superconnect_windows_source_endpoint_text_tests
    COMMAND superconnect_windows_source_endpoint_text_tests)

add_test(
    NAME superconnect_windows_shared_transport_product_fixture
    COMMAND "${CMAKE_COMMAND}"
        "-DSUPERCONNECT_WINDOWS_SOURCE_DIR=${CMAKE_CURRENT_SOURCE_DIR}"
        -P "${CMAKE_CURRENT_SOURCE_DIR}/tests/windows_transport_product_fixture.cmake")

add_library(superconnect_windows_commercial STATIC
    src/commercial/commercial_grant.cpp
    src/commercial/email_activation.cpp
    src/commercial/email_activation_json.cpp
    src/commercial/windows_checkout_callback.cpp
    src/commercial/windows_license_service_wire.cpp
    src/win/windows_commercial_access.cpp
    src/win/windows_commercial_access_platform.cpp
    src/win/windows_commercial_checkout_reference_platform.cpp
    src/win/windows_commercial_configuration.cpp
    src/win/windows_commercial_account_deletion.cpp
    src/win/windows_commercial_composition.cpp
    src/win/windows_commercial_device_proof_platform.cpp
    src/win/windows_commercial_fence.cpp
    src/win/windows_commercial_runtime.cpp
    src/win/windows_commercial_runtime_composition.cpp
    src/win/windows_commercial_runtime_json.cpp
    src/win/windows_commercial_runtime_platform.cpp)
target_sources(superconnect_windows_commercial PRIVATE
    src/win/windows_commercial_http.cpp)
target_sources(superconnect_windows_commercial PRIVATE
    src/win/windows_commercial_storage.cpp)
target_include_directories(superconnect_windows_commercial PUBLIC
    src ../commercial/include ../commercial/sdk/include)
target_link_libraries(superconnect_windows_commercial PUBLIC superconnect_commercial)
if(SUPERCONNECT_WINDOWS_COMMERCIAL_RUNTIME_SDK_ENABLED)
    target_compile_definitions(superconnect_windows_commercial PRIVATE
        SUPERCONNECT_WINDOWS_COMMERCIAL_RUNTIME_SDK=1)
    target_link_libraries(superconnect_windows_commercial PUBLIC commercial_sdk_ffi)
endif()
target_compile_features(superconnect_windows_commercial PUBLIC cxx_std_20)
if(MSVC)
    target_compile_options(superconnect_windows_commercial PRIVATE /W4 /permissive-)
else()
    target_compile_options(superconnect_windows_commercial PRIVATE
        -Wall -Wextra -Wpedantic -Werror)
endif()
if(WIN32)
    target_compile_definitions(superconnect_windows_commercial PRIVATE NOMINMAX)
    target_link_libraries(superconnect_windows_commercial PUBLIC
        bcrypt crypt32 gdi32 ole32 shell32 user32 winhttp)
endif()
add_executable(superconnect_windows_commercial_grant_tests
    tests/commercial_grant_tests.cpp)
target_link_libraries(superconnect_windows_commercial_grant_tests PRIVATE
    superconnect_windows_commercial)
add_test(NAME superconnect_windows_commercial_grant_tests
    COMMAND superconnect_windows_commercial_grant_tests)
add_executable(superconnect_windows_commercial_access_tests
    tests/commercial_access_tests.cpp)
target_link_libraries(superconnect_windows_commercial_access_tests PRIVATE
    superconnect_windows_commercial)
if(MSVC)
    target_compile_options(superconnect_windows_commercial_access_tests PRIVATE /W4 /permissive-)
else()
    target_compile_options(superconnect_windows_commercial_access_tests PRIVATE
        -Wall -Wextra -Wpedantic -Werror)
endif()
add_test(NAME superconnect_windows_commercial_access_tests
    COMMAND superconnect_windows_commercial_access_tests)
add_executable(superconnect_windows_commercial_composition_tests
    tests/commercial_composition_tests.cpp)
target_link_libraries(superconnect_windows_commercial_composition_tests PRIVATE
    superconnect_windows_commercial)
if(MSVC)
    target_compile_options(superconnect_windows_commercial_composition_tests PRIVATE /W4 /permissive-)
else()
    target_compile_options(superconnect_windows_commercial_composition_tests PRIVATE
        -Wall -Wextra -Wpedantic -Werror)
endif()
add_test(NAME superconnect_windows_commercial_composition_tests
    COMMAND superconnect_windows_commercial_composition_tests)
add_executable(superconnect_windows_commercial_runtime_tests
    tests/commercial_runtime_tests.cpp)
target_link_libraries(superconnect_windows_commercial_runtime_tests PRIVATE
    superconnect_windows_commercial)
if(MSVC)
    target_compile_options(superconnect_windows_commercial_runtime_tests PRIVATE
        /W4 /permissive- /utf-8)
else()
    target_compile_options(superconnect_windows_commercial_runtime_tests PRIVATE
        -Wall -Wextra -Wpedantic -Werror)
endif()
add_test(NAME superconnect_windows_commercial_runtime_tests
    COMMAND superconnect_windows_commercial_runtime_tests)
add_test(NAME superconnect_windows_commercial_runtime_product_fixture
    COMMAND "${CMAKE_COMMAND}"
        "-DSUPERCONNECT_WINDOWS_SOURCE_DIR=${CMAKE_CURRENT_SOURCE_DIR}"
        -P "${CMAKE_CURRENT_SOURCE_DIR}/tests/commercial_runtime_product_fixture.cmake")

foreach(codec IN ITEMS capability_intent_v2_wire capability_intent_profile_v2_wire)
    add_executable(superconnect_windows_${codec}_tests tests/${codec}_tests.cpp)
    target_link_libraries(superconnect_windows_${codec}_tests PRIVATE
        superconnect_windows_core)
    if(MSVC)
        target_compile_options(superconnect_windows_${codec}_tests PRIVATE /W4 /permissive-)
    else()
        target_compile_options(superconnect_windows_${codec}_tests PRIVATE
            -Wall -Wextra -Wpedantic -Werror)
    endif()
endforeach()
add_test(NAME superconnect_windows_capability_intent_v2_wire_shared_vectors
    COMMAND "${CMAKE_COMMAND}"
        "-DCODEC_EXECUTABLE=$<TARGET_FILE:superconnect_windows_capability_intent_v2_wire_tests>"
        "-DVECTOR_FILE=${CMAKE_CURRENT_SOURCE_DIR}/../proto/capability-intent-v2-vectors.json"
        -P "${CMAKE_CURRENT_SOURCE_DIR}/tests/capability_intent_v2_vector_fixture.cmake")
add_test(NAME superconnect_windows_capability_intent_profile_v2_wire_shared_vectors
    COMMAND "${CMAKE_COMMAND}"
        "-DCODEC_EXECUTABLE=$<TARGET_FILE:superconnect_windows_capability_intent_profile_v2_wire_tests>"
        "-DVECTOR_FILE=${CMAKE_CURRENT_SOURCE_DIR}/../proto/capability-intent-profile-v2-vectors.json"
        -P "${CMAKE_CURRENT_SOURCE_DIR}/tests/capability_intent_profile_v2_vector_fixture.cmake")

add_test(NAME superconnect_windows_capability_intent_v2_wire_product_fixture
    COMMAND "${CMAKE_COMMAND}"
        "-DSUPERCONNECT_WINDOWS_SOURCE_DIR=${CMAKE_CURRENT_SOURCE_DIR}"
        -P "${CMAKE_CURRENT_SOURCE_DIR}/tests/capability_intent_v2_wire_product_fixture.cmake")

add_executable(superconnect_windows_receiver_session_inspector_tests
    tests/receiver_session_inspector_tests.cpp
)
target_link_libraries(superconnect_windows_receiver_session_inspector_tests PRIVATE
    superconnect_windows_presentation)
if(MSVC)
    target_compile_options(superconnect_windows_receiver_session_inspector_tests PRIVATE
        /W4 /permissive- /utf-8)
else()
    target_compile_options(superconnect_windows_receiver_session_inspector_tests PRIVATE
        -Wall -Wextra -Wpedantic -Werror)
endif()
add_test(NAME superconnect_windows_receiver_session_inspector_tests
    COMMAND superconnect_windows_receiver_session_inspector_tests)
add_executable(superconnect_windows_gui_projection_tests
    tests/windows_gui_projection_tests.cpp)
target_link_libraries(superconnect_windows_gui_projection_tests PRIVATE
    superconnect_windows_presentation)
if(MSVC)
    target_compile_options(superconnect_windows_gui_projection_tests PRIVATE
        /W4 /permissive- /utf-8)
else()
    target_compile_options(superconnect_windows_gui_projection_tests PRIVATE
        -Wall -Wextra -Wpedantic -Werror)
endif()
add_test(NAME superconnect_windows_gui_projection_tests
    COMMAND superconnect_windows_gui_projection_tests)
add_test(NAME superconnect_windows_presentation_product_fixture
    COMMAND "${CMAKE_COMMAND}"
        "-DSUPERCONNECT_WINDOWS_SOURCE_DIR=${CMAKE_CURRENT_SOURCE_DIR}"
        -P "${CMAKE_CURRENT_SOURCE_DIR}/tests/presentation_product_fixture.cmake")
add_test(NAME superconnect_windows_session_inspector_product_fixture
    COMMAND "${CMAKE_COMMAND}"
        "-DSUPERCONNECT_WINDOWS_SOURCE_DIR=${CMAKE_CURRENT_SOURCE_DIR}"
        -P "${CMAKE_CURRENT_SOURCE_DIR}/tests/session_inspector_product_fixture.cmake")

find_program(SUPERCONNECT_THEME_NODE_EXECUTABLE NAMES node)
if(SUPERCONNECT_THEME_NODE_EXECUTABLE)
    add_test(NAME superconnect_windows_theme_tokens_current
        COMMAND "${SUPERCONNECT_THEME_NODE_EXECUTABLE}"
            "${CMAKE_CURRENT_SOURCE_DIR}/../tools/generate-theme-tokens.mjs" --check)
endif()
add_test(
    NAME superconnect_windows_product_composition_fixture
    COMMAND "${CMAKE_COMMAND}"
        "-DSUPERCONNECT_WINDOWS_SOURCE_DIR=${CMAKE_CURRENT_SOURCE_DIR}"
        -P "${CMAKE_CURRENT_SOURCE_DIR}/tests/product_composition_fixture.cmake"
)
add_test(
    NAME superconnect_windows_signed_reinspection_contract_fixture
    COMMAND "${CMAKE_COMMAND}"
        "-DSUPERCONNECT_WINDOWS_SOURCE_DIR=${CMAKE_CURRENT_SOURCE_DIR}"
        -P "${CMAKE_CURRENT_SOURCE_DIR}/tests/reinspect_signed_release_fixture.cmake"
)
add_test(
    NAME superconnect_windows_release_core_symbols_fixture
    COMMAND "${CMAKE_COMMAND}"
        "-DSUPERCONNECT_WINDOWS_SOURCE_DIR=${CMAKE_CURRENT_SOURCE_DIR}"
        "-DSUPERCONNECT_WINDOWS_FIXTURE_BINARY_DIR=${CMAKE_CURRENT_BINARY_DIR}/release-core-symbols-fixture"
        -P "${CMAKE_CURRENT_SOURCE_DIR}/tests/release_core_symbols_fixture.cmake"
)
add_executable(superconnect_windows_core_abi_observer_command_tests
    tests/core_abi_observer_command_tests.cpp
)
target_include_directories(superconnect_windows_core_abi_observer_command_tests PRIVATE src)
target_compile_features(superconnect_windows_core_abi_observer_command_tests PRIVATE cxx_std_20)
if(MSVC)
    target_compile_options(superconnect_windows_core_abi_observer_command_tests PRIVATE
        /W4 /permissive-)
else()
    target_compile_options(superconnect_windows_core_abi_observer_command_tests PRIVATE
        -Wall -Wextra -Wpedantic -Werror)
endif()
add_test(NAME superconnect_windows_core_abi_observer_command_tests
    COMMAND superconnect_windows_core_abi_observer_command_tests)
add_test(
    NAME superconnect_windows_core_abi_observer_product_fixture
    COMMAND "${CMAKE_COMMAND}"
        "-DSUPERCONNECT_WINDOWS_SOURCE_DIR=${CMAKE_CURRENT_SOURCE_DIR}"
        -P "${CMAKE_CURRENT_SOURCE_DIR}/tests/core_abi_observer_product_fixture.cmake"
)
if(NOT WIN32)
    add_test(
        NAME superconnect_windows_product_requires_rust_core
        COMMAND "${CMAKE_COMMAND}"
            "-DSUPERCONNECT_WINDOWS_SOURCE_DIR=${CMAKE_CURRENT_SOURCE_DIR}"
            "-DSUPERCONNECT_WINDOWS_FIXTURE_BINARY_DIR=${CMAKE_CURRENT_BINARY_DIR}/product-rust-gate-fixture"
            -P "${CMAKE_CURRENT_SOURCE_DIR}/tests/product_rust_gate_fixture.cmake"
    )
endif()

function(add_superconnect_windows_composition_test target source)
    add_executable(${target}
        tests/product_composition_tests.cpp
        ${source}
    )
    target_include_directories(${target} PRIVATE src ../core/include)
    if(MSVC)
        target_compile_options(${target} PRIVATE /W4 /permissive-)
    else()
        target_compile_options(${target} PRIVATE -Wall -Wextra -Wpedantic -Werror)
    endif()
    add_test(NAME ${target} COMMAND ${target})
endfunction()

add_superconnect_windows_composition_test(
    superconnect_windows_standard_composition_tests
    src/product/standard_composition.cpp
)
target_sources(superconnect_windows_standard_composition_tests PRIVATE
    src/product/standard_source_composition.cpp
)
add_executable(superconnect_windows_g1_mac_peer_internal_composition_tests
    tests/g1_mac_peer_internal_composition_tests.cpp
    src/product/g1_mac_peer_internal_composition.cpp
    src/product/standard_source_composition.cpp
)
target_include_directories(superconnect_windows_g1_mac_peer_internal_composition_tests PRIVATE
    src ../core/include)
if(MSVC)
    target_compile_options(superconnect_windows_g1_mac_peer_internal_composition_tests PRIVATE
        /W4 /permissive- /utf-8)
else()
    target_compile_options(superconnect_windows_g1_mac_peer_internal_composition_tests PRIVATE
        -Wall -Wextra -Wpedantic -Werror)
endif()
add_test(NAME superconnect_windows_g1_mac_peer_internal_composition_tests
    COMMAND superconnect_windows_g1_mac_peer_internal_composition_tests)
add_test(NAME superconnect_windows_g1_mac_peer_internal_product_fixture
    COMMAND "${CMAKE_COMMAND}"
        "-DSUPERCONNECT_WINDOWS_SOURCE_DIR=${CMAKE_CURRENT_SOURCE_DIR}"
        -P "${CMAKE_CURRENT_SOURCE_DIR}/tests/g1_mac_peer_internal_product_fixture.cmake")

add_executable(superconnect_windows_linux_development_internal_composition_tests
    tests/windows_linux_development_internal_composition_tests.cpp
    src/product/windows_linux_development_internal_composition.cpp
    src/product/standard_source_composition.cpp
)
target_include_directories(superconnect_windows_linux_development_internal_composition_tests PRIVATE
    src ../core/include)
if(MSVC)
    target_compile_options(superconnect_windows_linux_development_internal_composition_tests PRIVATE
        /W4 /permissive- /utf-8)
else()
    target_compile_options(superconnect_windows_linux_development_internal_composition_tests PRIVATE
        -Wall -Wextra -Wpedantic -Werror)
endif()
add_test(NAME superconnect_windows_linux_development_internal_composition_tests
    COMMAND superconnect_windows_linux_development_internal_composition_tests)
add_test(NAME superconnect_windows_linux_development_internal_product_fixture
    COMMAND "${CMAKE_COMMAND}"
        "-DSUPERCONNECT_WINDOWS_SOURCE_DIR=${CMAKE_CURRENT_SOURCE_DIR}"
        -P "${CMAKE_CURRENT_SOURCE_DIR}/tests/windows_linux_development_internal_product_fixture.cmake")

add_executable(superconnect_windows_core_tests
    tests/core_tests.cpp
    src/core/control_json.cpp
)
target_link_libraries(superconnect_windows_core_tests PRIVATE superconnect_windows_core)
if(WIN32)
    target_sources(superconnect_windows_core_tests PRIVATE
        src/win/cng_receiver_authenticator.cpp
    )
    target_link_libraries(superconnect_windows_core_tests PRIVATE
        bcrypt
        crypt32
        ole32
        shell32
    )
    target_compile_definitions(superconnect_windows_core_tests PRIVATE
        UNICODE _UNICODE NOMINMAX WIN32_LEAN_AND_MEAN
        WINVER=0x0A00 _WIN32_WINNT=0x0A00
    )
    if(MSVC)
        target_compile_options(superconnect_windows_core_tests PRIVATE /W4 /permissive-)
    endif()
endif()
add_test(NAME superconnect_windows_core_tests COMMAND superconnect_windows_core_tests)
set(SUPERCONNECT_WINDOWS_RECEIVER_PRESENTATION_VECTORS
        "${CMAKE_CURRENT_SOURCE_DIR}/tests/generated/ReceiverPresentationVectors.generated.h")
    add_executable(superconnect_windows_rust_receiver_presentation_active_tests
        tests/rust_receiver_presentation_active_tests.cpp
        "${SUPERCONNECT_WINDOWS_RECEIVER_PRESENTATION_VECTORS}"
    )
    target_include_directories(superconnect_windows_rust_receiver_presentation_active_tests PRIVATE
        "${CMAKE_CURRENT_SOURCE_DIR}/tests/generated"
        ../core/include
    )
    target_link_libraries(superconnect_windows_rust_receiver_presentation_active_tests PRIVATE
        superconnect_windows_core
        superconnect_windows_presentation
        superconnect_core
    )
    if(MSVC)
        target_compile_options(superconnect_windows_rust_receiver_presentation_active_tests PRIVATE
            /W4 /permissive-)
    else()
        target_compile_options(superconnect_windows_rust_receiver_presentation_active_tests PRIVATE
            -Wall -Wextra -Wpedantic -Werror)
    endif()
    add_test(
        NAME superconnect_windows_rust_receiver_presentation_active_tests
        COMMAND superconnect_windows_rust_receiver_presentation_active_tests
    )

    set(SUPERCONNECT_WINDOWS_ADMISSION_VECTORS
        "${CMAKE_CURRENT_SOURCE_DIR}/tests/generated/SessionAdmissionVectors.generated.h")

    add_executable(superconnect_windows_rust_admission_active_tests
        tests/rust_admission_active_tests.cpp
        "${SUPERCONNECT_WINDOWS_ADMISSION_VECTORS}"
    )
    target_include_directories(superconnect_windows_rust_admission_active_tests PRIVATE
        "${CMAKE_CURRENT_SOURCE_DIR}/tests/generated"
        ../core/include
    )
    target_link_libraries(superconnect_windows_rust_admission_active_tests PRIVATE
        superconnect_windows_core
        superconnect_core
    )
    if(MSVC)
        target_compile_options(superconnect_windows_rust_admission_active_tests PRIVATE
            /W4 /permissive-
        )
    else()
        target_compile_options(superconnect_windows_rust_admission_active_tests PRIVATE
            -Wall -Wextra -Wpedantic -Werror
        )
    endif()
    add_test(
        NAME superconnect_windows_rust_admission_active_tests
        COMMAND superconnect_windows_rust_admission_active_tests
    )

    add_executable(superconnect_windows_rust_session_active_tests
        tests/rust_session_active_tests.cpp
    )
    target_link_libraries(superconnect_windows_rust_session_active_tests PRIVATE
        superconnect_windows_core
        superconnect_core
    )
    if(MSVC)
        target_compile_options(superconnect_windows_rust_session_active_tests PRIVATE
            /W4 /permissive-
        )
    else()
        target_compile_options(superconnect_windows_rust_session_active_tests PRIVATE
            -Wall -Wextra -Wpedantic -Werror
        )
    endif()
    add_test(
        NAME superconnect_windows_rust_session_active_tests
        COMMAND superconnect_windows_rust_session_active_tests
    )
    add_executable(superconnect_windows_rust_capability_active_tests
        tests/rust_capability_active_tests.cpp
        src/product/standard_composition.cpp
    )
    target_link_libraries(superconnect_windows_rust_capability_active_tests PRIVATE
        superconnect_windows_core
        superconnect_core
    )
    if(MSVC)
        target_compile_options(superconnect_windows_rust_capability_active_tests PRIVATE
            /W4 /permissive-
        )
    else()
        target_compile_options(superconnect_windows_rust_capability_active_tests PRIVATE
            -Wall -Wextra -Wpedantic -Werror
        )
    endif()
    add_test(
        NAME superconnect_windows_rust_capability_active_tests
        COMMAND superconnect_windows_rust_capability_active_tests
    )
    add_executable(superconnect_windows_rust_input_ownership_active_tests
        tests/rust_input_ownership_active_tests.cpp
    )
    target_link_libraries(superconnect_windows_rust_input_ownership_active_tests PRIVATE
        superconnect_windows_core
        superconnect_core
    )
    if(MSVC)
        target_compile_options(superconnect_windows_rust_input_ownership_active_tests PRIVATE
            /W4 /permissive-
        )
    else()
        target_compile_options(superconnect_windows_rust_input_ownership_active_tests PRIVATE
            -Wall -Wextra -Wpedantic -Werror
        )
    endif()
    add_test(
        NAME superconnect_windows_rust_input_ownership_active_tests
        COMMAND superconnect_windows_rust_input_ownership_active_tests
    )
    set(SUPERCONNECT_WINDOWS_LISTENER_VECTORS
        "${CMAKE_CURRENT_SOURCE_DIR}/tests/generated/ListenerLifecycleVectors.generated.h")
    add_executable(superconnect_windows_rust_listener_lifecycle_active_tests
        tests/rust_listener_lifecycle_active_tests.cpp
        "${SUPERCONNECT_WINDOWS_LISTENER_VECTORS}"
    )
    target_include_directories(superconnect_windows_rust_listener_lifecycle_active_tests PRIVATE
        "${CMAKE_CURRENT_SOURCE_DIR}/tests/generated"
        ../core/include
    )
    target_link_libraries(superconnect_windows_rust_listener_lifecycle_active_tests PRIVATE
        superconnect_windows_core
        superconnect_core
    )
    if(MSVC)
        target_compile_options(superconnect_windows_rust_listener_lifecycle_active_tests PRIVATE
            /W4 /permissive-
        )
    else()
        target_compile_options(superconnect_windows_rust_listener_lifecycle_active_tests PRIVATE
            -Wall -Wextra -Wpedantic -Werror
        )
    endif()
    add_test(
        NAME superconnect_windows_rust_listener_lifecycle_active_tests
        COMMAND superconnect_windows_rust_listener_lifecycle_active_tests
    )
    add_executable(superconnect_windows_receiver_session_active_tests
        tests/receiver_session_active_tests.cpp
        src/core/control_json.cpp
    )
    target_link_libraries(superconnect_windows_receiver_session_active_tests PRIVATE
        superconnect_windows_core
        superconnect_core
    )
    if(MSVC)
        target_compile_options(superconnect_windows_receiver_session_active_tests PRIVATE
            /W4 /permissive-
        )
    else()
        target_compile_options(superconnect_windows_receiver_session_active_tests PRIVATE
            -Wall -Wextra -Wpedantic -Werror
        )
    endif()
    add_test(
        NAME superconnect_windows_receiver_session_active_tests
        COMMAND superconnect_windows_receiver_session_active_tests
    )
    add_executable(superconnect_windows_source_session_active_tests
        tests/source_session_active_tests.cpp
    )
    target_link_libraries(superconnect_windows_source_session_active_tests PRIVATE
        superconnect_windows_core
        superconnect_core
    )
    if(MSVC)
        target_compile_options(superconnect_windows_source_session_active_tests PRIVATE
            /W4 /permissive-
        )
    else()
        target_compile_options(superconnect_windows_source_session_active_tests PRIVATE
            -Wall -Wextra -Wpedantic -Werror
        )
    endif()
    add_test(
        NAME superconnect_windows_source_session_active_tests
        COMMAND superconnect_windows_source_session_active_tests
    )
    add_executable(superconnect_windows_receiver_progress_active_tests
        tests/receiver_progress_active_tests.cpp
    )
    target_link_libraries(superconnect_windows_receiver_progress_active_tests PRIVATE
        superconnect_windows_core
        superconnect_core
    )
    if(MSVC)
        target_compile_options(superconnect_windows_receiver_progress_active_tests PRIVATE
            /W4 /permissive-
        )
    else()
        target_compile_options(superconnect_windows_receiver_progress_active_tests PRIVATE
            -Wall -Wextra -Wpedantic -Werror
        )
    endif()
    add_test(
        NAME superconnect_windows_receiver_progress_active_tests
        COMMAND superconnect_windows_receiver_progress_active_tests
    )
    find_program(SUPERCONNECT_NODE_EXECUTABLE NAMES node)
    if(SUPERCONNECT_NODE_EXECUTABLE)
        add_test(
            NAME superconnect_windows_receiver_presentation_vectors_current
            COMMAND "${CMAKE_COMMAND}"
                "-DNODE_EXECUTABLE=${SUPERCONNECT_NODE_EXECUTABLE}"
                "-DGENERATOR=${CMAKE_CURRENT_SOURCE_DIR}/tests/generate_receiver_presentation_vectors.mjs"
                "-DEXPECTED=${SUPERCONNECT_WINDOWS_RECEIVER_PRESENTATION_VECTORS}"
                "-DOUTPUT=${CMAKE_CURRENT_BINARY_DIR}/ReceiverPresentationVectors.checked.h"
                -P "${CMAKE_CURRENT_SOURCE_DIR}/tests/receiver_presentation_vector_fixture.cmake"
        )
        add_test(
            NAME superconnect_windows_admission_vectors_current
            COMMAND "${CMAKE_COMMAND}"
                "-DNODE_EXECUTABLE=${SUPERCONNECT_NODE_EXECUTABLE}"
                "-DGENERATOR=${CMAKE_CURRENT_SOURCE_DIR}/../shared/lifecycle/generate-session-admission-cpp.mjs"
                "-DEXPECTED=${SUPERCONNECT_WINDOWS_ADMISSION_VECTORS}"
                "-DOUTPUT=${CMAKE_CURRENT_BINARY_DIR}/SessionAdmissionVectors.checked.h"
                -P "${CMAKE_CURRENT_SOURCE_DIR}/tests/admission_vector_fixture.cmake"
        )
        add_test(
            NAME superconnect_windows_listener_vectors_current
            COMMAND "${CMAKE_COMMAND}"
                "-DNODE_EXECUTABLE=${SUPERCONNECT_NODE_EXECUTABLE}"
                "-DGENERATOR=${CMAKE_CURRENT_SOURCE_DIR}/../shared/lifecycle/generate-listener-lifecycle-cpp.mjs"
                "-DEXPECTED=${SUPERCONNECT_WINDOWS_LISTENER_VECTORS}"
                "-DOUTPUT=${CMAKE_CURRENT_BINARY_DIR}/ListenerLifecycleVectors.checked.h"
                -P "${CMAKE_CURRENT_SOURCE_DIR}/tests/listener_vector_fixture.cmake"
        )
    endif()

add_test(
        NAME superconnect_windows_rust_core_tests
        COMMAND ${SUPERCONNECT_CARGO_COMMAND} test
            --locked
            --manifest-path "${SUPERCONNECT_RUST_MANIFEST}"
            --target-dir "${SUPERCONNECT_RUST_TARGET_DIR}"
    )

if(SUPERCONNECT_BUILD_WINDOWS_PRODUCT)
    enable_language(RC)
    include(cmake/ReleaseCoreSymbols.cmake)

    add_library(superconnect_windows_transport_adapter STATIC
        src/win/windows_transport_endpoint.cpp)
    target_include_directories(superconnect_windows_transport_adapter PUBLIC
        src ../transport/include)
    target_compile_features(superconnect_windows_transport_adapter PUBLIC cxx_std_20)
    target_compile_definitions(superconnect_windows_transport_adapter PRIVATE
        UNICODE _UNICODE NOMINMAX WIN32_LEAN_AND_MEAN
        WINVER=0x0A00 _WIN32_WINNT=0x0A00
    )
    target_link_libraries(superconnect_windows_transport_adapter PUBLIC ws2_32)
    if(MSVC)
        target_compile_options(superconnect_windows_transport_adapter PRIVATE
            /W4 /permissive- /utf-8)
    endif()

    add_library(superconnect_windows_receiver_baseline STATIC
        src/win/cng_receiver_authenticator.cpp
        src/win/d3d11_video_renderer.cpp
        src/win/mf_video_decoder.cpp
        src/win/windows_input_capture.cpp
        src/win/windows_input_ownership_host.cpp
        src/win/windows_phone_control.cpp
        src/win/windows_product_admission.cpp
        src/win/windows_receiver_listener.cpp
        src/win/windows_receiver_identity.cpp
        src/win/windows_receiver_admission.cpp
        src/win/windows_receiver_server.cpp
        src/win/windows_receiver_writer.cpp
        src/win/windows_receiver_control.cpp
        src/win/windows_receiver_runtime.cpp
        src/win/windows_single_instance.cpp
        src/win/windows_receiver_view.cpp
        src/win/windows_activation_view_native.cpp
        src/win/windows_session_inspector_mailbox.cpp
        src/win/windows_session_inspector_view.cpp
        src/win/windows_video_pipeline.cpp
        src/win/windows_video_input_geometry.cpp
        src/win/windows_window_controller.cpp
        src/win/windows_device_home.cpp
        src/win/windows_mirror_window.cpp
    )
    target_link_libraries(superconnect_windows_receiver_baseline PUBLIC
        superconnect_windows_core
        superconnect_windows_presentation
        superconnect_core
        superconnect_windows_commercial
        superconnect_transport
        superconnect_windows_transport_adapter
        advapi32
        bcrypt
        crypt32
        gdi32
        user32
        wtsapi32
        d3d11
        dxgi
        mf
        mfplat
        mfuuid
        ole32
        oleaut32
        shell32
        wmcodecdspuuid
        ws2_32
    )
    target_compile_definitions(superconnect_windows_receiver_baseline PRIVATE
        UNICODE _UNICODE NOMINMAX WIN32_LEAN_AND_MEAN
        WINVER=0x0A00 _WIN32_WINNT=0x0A00
    )
    if(MSVC)
        target_compile_options(superconnect_windows_receiver_baseline PRIVATE
            /W4 /permissive- /utf-8)
    endif()

    add_library(superconnect_windows_source_native STATIC
        src/win/cng_source_authenticator.cpp
        src/win/h264_annex_b.cpp
        src/win/mf_h264_source_encoder.cpp
        src/win/source_bgra_to_nv12.cpp
        src/win/windows_peer_secret_store.cpp
        src/win/windows_source_capture.cpp
        src/win/windows_source_controller.cpp
        src/win/windows_source_endpoint_text.cpp
        src/win/windows_source_frame_copy.cpp
        src/win/windows_source_runtime.cpp
        src/win/windows_source_runtime_connection.cpp
        src/win/windows_source_runtime_effects.cpp
        src/win/windows_source_runtime_media.cpp
        src/win/windows_source_transport.cpp
        src/win/windows_source_view.cpp
    )
    target_include_directories(superconnect_windows_source_native PUBLIC
        src ../core/include ../transport/include)
    target_compile_features(superconnect_windows_source_native PUBLIC cxx_std_20)
    target_compile_definitions(superconnect_windows_source_native PRIVATE
        UNICODE _UNICODE NOMINMAX WIN32_LEAN_AND_MEAN
        WINVER=0x0A00 _WIN32_WINNT=0x0A00
    )
    target_link_libraries(superconnect_windows_source_native PUBLIC
        superconnect_windows_core
        superconnect_core
        superconnect_transport
        superconnect_windows_transport_adapter
        bcrypt
        crypt32
        d3d11
        dxgi
        mf
        mfplat
        mfuuid
        ole32
        shell32
        user32
        windowsapp
        wmcodecdspuuid
        ws2_32
    )
    if(MSVC)
        target_compile_options(superconnect_windows_source_native PRIVATE
            /W4 /permissive- /utf-8)
    endif()

    add_executable(superconnect_windows_source_capture_encoder_tests
        tests/windows_source_capture_encoder_tests.cpp
    )
    target_link_libraries(superconnect_windows_source_capture_encoder_tests PRIVATE
        superconnect_windows_source_native
        superconnect_windows_receiver_baseline
    )
    if(MSVC)
        target_compile_options(superconnect_windows_source_capture_encoder_tests PRIVATE
            /W4 /permissive- /utf-8)
    endif()
    add_test(
        NAME superconnect_windows_source_capture_encoder_tests
        COMMAND superconnect_windows_source_capture_encoder_tests
    )

    add_executable(superconnect_windows_standard_admission_tests
        tests/windows_product_admission_tests.cpp
        src/product/standard_composition.cpp
        src/product/standard_source_composition.cpp
    )
    target_link_libraries(superconnect_windows_standard_admission_tests PRIVATE
        superconnect_windows_receiver_baseline)
    add_executable(superconnect_windows_g1_mac_peer_internal_admission_tests
        tests/windows_product_admission_tests.cpp
        src/product/g1_mac_peer_internal_composition.cpp
        src/product/standard_source_composition.cpp
    )
    target_compile_definitions(
        superconnect_windows_g1_mac_peer_internal_admission_tests PRIVATE
        SUPERCONNECT_EXPECT_G1_MAC_PEER_INTERNAL=1)
    target_link_libraries(superconnect_windows_g1_mac_peer_internal_admission_tests PRIVATE
        superconnect_windows_receiver_baseline)
    add_executable(superconnect_windows_linux_development_internal_admission_tests
        tests/windows_product_admission_tests.cpp
        src/product/windows_linux_development_internal_composition.cpp
        src/product/standard_source_composition.cpp
    )
    target_compile_definitions(
        superconnect_windows_linux_development_internal_admission_tests PRIVATE
        SUPERCONNECT_EXPECT_WINDOWS_LINUX_DEVELOPMENT_INTERNAL=1)
    target_link_libraries(superconnect_windows_linux_development_internal_admission_tests PRIVATE
        superconnect_windows_receiver_baseline)
    if(MSVC)
        foreach(target IN ITEMS
                superconnect_windows_standard_admission_tests
                superconnect_windows_g1_mac_peer_internal_admission_tests
                superconnect_windows_linux_development_internal_admission_tests)
            target_compile_options(${target} PRIVATE /W4 /permissive- /utf-8)
        endforeach()
    endif()
    add_test(NAME superconnect_windows_standard_admission_tests
        COMMAND superconnect_windows_standard_admission_tests)
    add_test(NAME superconnect_windows_g1_mac_peer_internal_admission_tests
        COMMAND superconnect_windows_g1_mac_peer_internal_admission_tests)
    add_test(NAME superconnect_windows_linux_development_internal_admission_tests
        COMMAND superconnect_windows_linux_development_internal_admission_tests)

    add_executable(superconnect_windows_video_buffer_wipe_tests
        tests/windows_video_buffer_wipe_tests.cpp
    )
    target_include_directories(superconnect_windows_video_buffer_wipe_tests PRIVATE src)
    if(MSVC)
        target_compile_options(superconnect_windows_video_buffer_wipe_tests PRIVATE
            /W4 /permissive- /utf-8)
    endif()
    add_test(
        NAME superconnect_windows_video_buffer_wipe_tests
        COMMAND superconnect_windows_video_buffer_wipe_tests
    )

    add_executable(superconnect_windows_receiver_stop_tests tests/windows_receiver_stop_tests.cpp)
    target_link_libraries(superconnect_windows_receiver_stop_tests PRIVATE superconnect_windows_receiver_baseline)
    if(MSVC)
        target_compile_options(superconnect_windows_receiver_stop_tests PRIVATE /W4 /permissive- /utf-8)
    endif()
    add_test(NAME superconnect_windows_receiver_cancel_tests COMMAND superconnect_windows_receiver_stop_tests cancel)
    add_test(NAME superconnect_windows_receiver_app_stop_tests COMMAND superconnect_windows_receiver_stop_tests app)
    set_tests_properties(superconnect_windows_receiver_cancel_tests superconnect_windows_receiver_app_stop_tests
        PROPERTIES TIMEOUT 20)
    add_executable(superconnect_windows_mirror_geometry_tests tests/windows_mirror_geometry_tests.cpp)
    add_executable(superconnect_windows_device_home_tests
        tests/windows_device_home_tests.cpp
        src/product/standard_composition.cpp
        src/product/standard_source_composition.cpp
    )
    target_link_libraries(superconnect_windows_device_home_tests PRIVATE superconnect_windows_receiver_baseline superconnect_windows_source_native)
    if(MSVC)
        target_compile_options(superconnect_windows_device_home_tests PRIVATE /W4 /permissive- /utf-8)
    endif()
    add_test(NAME superconnect_windows_device_home_tests COMMAND superconnect_windows_device_home_tests)
    add_executable(superconnect_windows_product_mirror_pipeline_tests
        tests/windows_product_mirror_pipeline_tests.cpp
        src/product/standard_composition.cpp
        src/product/standard_source_composition.cpp
    )
    target_link_libraries(superconnect_windows_product_mirror_pipeline_tests PRIVATE
        superconnect_windows_receiver_baseline
        superconnect_windows_source_native
    )
    if(MSVC)
        target_compile_options(superconnect_windows_product_mirror_pipeline_tests PRIVATE
            /W4 /permissive- /utf-8)
    endif()
    add_executable(superconnect_windows_phone_control_tests
        tests/windows_phone_control_tests.cpp
        src/product/standard_composition.cpp)
    target_link_libraries(superconnect_windows_phone_control_tests PRIVATE superconnect_windows_receiver_baseline)
    if(MSVC)
        target_compile_options(superconnect_windows_phone_control_tests PRIVATE /W4 /permissive- /utf-8)
    endif()
    add_test(NAME superconnect_windows_phone_control_tests COMMAND superconnect_windows_phone_control_tests)
    target_link_libraries(superconnect_windows_mirror_geometry_tests PRIVATE superconnect_windows_receiver_baseline)
    if(MSVC)
        target_compile_options(superconnect_windows_mirror_geometry_tests PRIVATE /W4 /permissive- /utf-8)
    endif()
    add_test(NAME superconnect_windows_mirror_geometry_tests COMMAND superconnect_windows_mirror_geometry_tests)

    add_executable(superconnect_windows_source_runtime_tests
        tests/windows_source_runtime_tests.cpp
        src/product/standard_composition.cpp
        src/product/standard_source_composition.cpp
    )
    target_link_libraries(superconnect_windows_source_runtime_tests PRIVATE
        superconnect_windows_source_native
    )
    if(MSVC)
        target_compile_options(superconnect_windows_source_runtime_tests PRIVATE
            /W4 /permissive- /utf-8)
    endif()
    add_test(
        NAME superconnect_windows_source_runtime_tests
        COMMAND superconnect_windows_source_runtime_tests
    )

    add_executable(superconnect_windows_source_transport_tests
        tests/windows_source_transport_tests.cpp
    )
    target_link_libraries(superconnect_windows_source_transport_tests PRIVATE
        superconnect_windows_source_native)
    target_compile_features(superconnect_windows_source_transport_tests PRIVATE cxx_std_20)
    if(MSVC)
        target_compile_options(superconnect_windows_source_transport_tests PRIVATE
            /W4 /permissive- /utf-8)
    endif()
    add_test(NAME superconnect_windows_source_transport_tests
        COMMAND superconnect_windows_source_transport_tests)
    set_tests_properties(superconnect_windows_source_transport_tests PROPERTIES TIMEOUT 30)

    add_executable(superconnect_windows_android_lab_tests
        tests/windows_android_lab_test.cpp
        tests/windows_android_lab_support.cpp
        tests/windows_android_wgc_capture.cpp
    )
    target_link_libraries(superconnect_windows_android_lab_tests PRIVATE
        superconnect_windows_source_native
        dwmapi
    )
    target_compile_definitions(superconnect_windows_android_lab_tests PRIVATE
        WIN32_LEAN_AND_MEAN NOMINMAX
    )
    if(MSVC)
        target_compile_options(superconnect_windows_android_lab_tests PRIVATE
            /W4 /permissive- /utf-8)
    endif()
    add_test(
        NAME superconnect_windows_android_lab_tests
        COMMAND superconnect_windows_android_lab_tests
    )
    set_tests_properties(superconnect_windows_android_lab_tests PROPERTIES
        SKIP_RETURN_CODE 77
        TIMEOUT 130
    )
    function(add_superconnect_windows_product target composition resource)
        add_executable(${target} WIN32
            src/win/receiver_main.cpp
            src/win/windows_product_main.cpp
            src/win/windows_source_product_runtime.cpp
            src/win/windows_core_abi_observer.cpp
            src/product/standard_source_composition.cpp
            ${composition}
            ${resource}
        )
        target_link_libraries(${target} PRIVATE
            superconnect_windows_receiver_baseline
            superconnect_windows_source_native
        )
        target_compile_definitions(${target} PRIVATE
            UNICODE _UNICODE NOMINMAX WIN32_LEAN_AND_MEAN
            WINVER=0x0A00 _WIN32_WINNT=0x0A00
        )
        if(MSVC)
            target_compile_options(${target} PRIVATE /W4 /permissive- /utf-8)
            target_link_options(${target} PRIVATE
                "/MAP:$<TARGET_FILE_DIR:${target}>/$<TARGET_FILE_BASE_NAME:${target}>.map")
        endif()
        superconnect_export_release_core_symbols(
            ${target} "${CMAKE_CURRENT_SOURCE_DIR}/release_core_symbols.txt")
    endfunction()

    add_superconnect_windows_product(superconnect_windows_standard
        src/product/standard_composition.cpp
        src/product/standard.rc
    )
    set_target_properties(superconnect_windows_standard PROPERTIES OUTPUT_NAME "superconnect")
    if(SUPERCONNECT_BUILD_WINDOWS_G1_MAC_PEER_INTERNAL)
        add_superconnect_windows_product(superconnect_windows_g1_mac_peer_internal
            src/product/g1_mac_peer_internal_composition.cpp
            src/product/g1_mac_peer_internal.rc
        )
        target_compile_definitions(superconnect_windows_g1_mac_peer_internal PRIVATE
            SUPERCONNECT_WINDOWS_G1_MAC_PEER_INTERNAL=1)
        set_target_properties(superconnect_windows_g1_mac_peer_internal PROPERTIES
            OUTPUT_NAME "superconnect-g1-mac-peer-internal")
    endif()
    if(SUPERCONNECT_BUILD_WINDOWS_LINUX_DEVELOPMENT_INTERNAL)
        add_superconnect_windows_product(superconnect_windows_linux_development_internal
            src/product/windows_linux_development_internal_composition.cpp
            src/product/windows_linux_development_internal.rc
        )
        target_compile_definitions(superconnect_windows_linux_development_internal PRIVATE
            SUPERCONNECT_WINDOWS_LINUX_DEVELOPMENT_INTERNAL=1)
        set_target_properties(superconnect_windows_linux_development_internal PROPERTIES
            OUTPUT_NAME "superconnect-windows-linux-development-internal")
    endif()
    if(SUPERCONNECT_WINDOWS_COMMERCIAL_RUNTIME_CONFIG_PATH)
        install(FILES "${SUPERCONNECT_WINDOWS_COMMERCIAL_RUNTIME_CONFIG_PATH}"
            DESTINATION . RENAME commercial-runtime-config.json
            COMPONENT superconnect_standard)
        install(FILES "${SUPERCONNECT_WINDOWS_COMMERCIAL_RUNTIME_TRUST_CONFIG_PATH}"
            DESTINATION . RENAME commercial-runtime-trust-config.json
            COMPONENT superconnect_standard)
    endif()

    install(TARGETS superconnect_windows_standard
        RUNTIME DESTINATION .
        COMPONENT superconnect_standard
    )

    find_program(SUPERCONNECT_POWERSHELL_EXECUTABLE NAMES powershell pwsh REQUIRED)
    if(SUPERCONNECT_BUILD_WINDOWS_G1_MAC_PEER_INTERNAL)
        add_test(NAME superconnect_windows_g1_mac_peer_internal_artifacts
            COMMAND "${SUPERCONNECT_POWERSHELL_EXECUTABLE}"
                -NoProfile
                -ExecutionPolicy Bypass
                -File "${CMAKE_CURRENT_SOURCE_DIR}/tests/check_g1_mac_peer_internal_artifacts.ps1"
                -InternalExe "$<TARGET_FILE:superconnect_windows_g1_mac_peer_internal>"
                -InternalMap "$<TARGET_FILE_DIR:superconnect_windows_g1_mac_peer_internal>/$<TARGET_FILE_BASE_NAME:superconnect_windows_g1_mac_peer_internal>.map"
                -StandardExe "$<TARGET_FILE:superconnect_windows_standard>"
                -StandardMap "$<TARGET_FILE_DIR:superconnect_windows_standard>/$<TARGET_FILE_BASE_NAME:superconnect_windows_standard>.map")
    endif()
    add_test(
        NAME superconnect_windows_android_wgc_launcher_opt_in
        COMMAND "${SUPERCONNECT_POWERSHELL_EXECUTABLE}" -NoProfile -NonInteractive
            -ExecutionPolicy Bypass -File
            "${CMAKE_CURRENT_SOURCE_DIR}/tests/run_android_wgc_lab_interactive.ps1"
    )
    set_tests_properties(superconnect_windows_android_wgc_launcher_opt_in PROPERTIES
        SKIP_RETURN_CODE 77
    )
    find_program(SUPERCONNECT_PYTHON_EXECUTABLE NAMES python python3 REQUIRED)
    if(SUPERCONNECT_RUST_TARGET MATCHES "^aarch64-")
        set(SUPERCONNECT_CORE_ABI_OBSERVER_ARCHITECTURE arm64)
    else()
        set(SUPERCONNECT_CORE_ABI_OBSERVER_ARCHITECTURE x86_64)
    endif()
    add_test(
        NAME superconnect_windows_core_abi_observer_products
        COMMAND "${SUPERCONNECT_POWERSHELL_EXECUTABLE}"
            -NoProfile
            -ExecutionPolicy Bypass
            -File "${CMAKE_CURRENT_SOURCE_DIR}/tests/check_core_abi_observer_products.ps1"
            -StandardExe "$<TARGET_FILE:superconnect_windows_standard>"
            -PythonExecutable "${SUPERCONNECT_PYTHON_EXECUTABLE}"
            -Oracle "${CMAKE_CURRENT_SOURCE_DIR}/../tools/core_abi_behavior_evidence.py"
            -Architecture "${SUPERCONNECT_CORE_ABI_OBSERVER_ARCHITECTURE}"
    )
    set_tests_properties(superconnect_windows_core_abi_observer_products
        PROPERTIES TIMEOUT 90)
    add_test(NAME superconnect_windows_removed_code_link_map_fixture
        COMMAND "${CMAKE_COMMAND}"
            "-DSUPERCONNECT_POWERSHELL_EXECUTABLE=${SUPERCONNECT_POWERSHELL_EXECUTABLE}"
            "-DARTIFACT_GATE=${CMAKE_CURRENT_SOURCE_DIR}/tests/check_product_artifacts.ps1"
            -P "${CMAKE_CURRENT_SOURCE_DIR}/tests/removed_code_link_map_fixture.cmake")
    add_test(
        NAME superconnect_windows_product_artifacts
        COMMAND "${SUPERCONNECT_POWERSHELL_EXECUTABLE}"
            -NoProfile
            -ExecutionPolicy Bypass
            -File "${CMAKE_CURRENT_SOURCE_DIR}/tests/check_product_artifacts.ps1"
            -StandardExe "$<TARGET_FILE:superconnect_windows_standard>"
            -StandardMap "$<TARGET_FILE_DIR:superconnect_windows_standard>/$<TARGET_FILE_BASE_NAME:superconnect_windows_standard>.map"
    )
endif()
