cmake_minimum_required(VERSION 3.22.1)
project(superconnect_android_wire LANGUAGES C CXX)

if(NOT DEFINED SC_REPO_ROOT)
    get_filename_component(SC_REPO_ROOT "${CMAKE_CURRENT_LIST_DIR}/../.." ABSOLUTE)
endif()

option(SC_ANDROID_STANDARD_SOURCE_SESSION "Include the Standard source-session runtime" ON)
if(NOT SC_ANDROID_STANDARD_SOURCE_SESSION)
    message(FATAL_ERROR "android_standard_source_session_required")
endif()
set(SC_ANDROID_CORE_EDITION "standard")
set(SC_CORE_FFI_VARIANT "full")
set(SC_CORE_FFI_OUTPUT_ROOT
    "${CMAKE_CURRENT_BINARY_DIR}/core-ffi-output/${SC_ANDROID_CORE_EDITION}")
set(SC_CORE_CARGO_TARGET_DIR
    "${CMAKE_CURRENT_BINARY_DIR}/core-ffi-cargo-target/${SC_ANDROID_CORE_EDITION}")
set(SC_CORE_ARCHIVE
    "${SC_CORE_FFI_OUTPUT_ROOT}/aarch64-linux-android/ffi-release/libsuperconnect_core.a")
set(SC_COMMERCIAL_FFI_OUTPUT_ROOT "${CMAKE_CURRENT_BINARY_DIR}/commercial-ffi-output")
set(SC_COMMERCIAL_CARGO_TARGET_DIR "${CMAKE_CURRENT_BINARY_DIR}/commercial-ffi-cargo-target")
set(SC_COMMERCIAL_ARCHIVE
    "${SC_COMMERCIAL_FFI_OUTPUT_ROOT}/aarch64-linux-android/ffi-release/libsuperconnect_commercial.a")

# The provider-neutral runtime SDK is an optional, prebuilt dependency.  Its build and provenance
# are owned by the commercial-platform checkout; this Android graph only consumes the pinned
# include/archive pair.  An absent pair deliberately keeps the legacy direct/Store composition
# buildable and leaves the new runtime path unavailable at composition time.
set(SC_COMMERCIAL_RUNTIME_SDK_ROOT
    ""
    CACHE PATH "Pinned Commercial Runtime SDK archive root")
set(SC_COMMERCIAL_RUNTIME_SDK_HEADER
    "${SC_COMMERCIAL_RUNTIME_SDK_ROOT}/include/commercial_sdk.h")
set(SC_COMMERCIAL_RUNTIME_SDK_ARCHIVE
    "${SC_COMMERCIAL_RUNTIME_SDK_ROOT}/lib/libcommercial_sdk_ffi.a")
set(SC_COMMERCIAL_RUNTIME_SDK_BUILD_METADATA
    "${SC_COMMERCIAL_RUNTIME_SDK_ROOT}/build.json")
if(NOT SC_COMMERCIAL_RUNTIME_SDK_ROOT STREQUAL "" AND
   EXISTS "${SC_COMMERCIAL_RUNTIME_SDK_HEADER}" AND
   EXISTS "${SC_COMMERCIAL_RUNTIME_SDK_ARCHIVE}" AND
   EXISTS "${SC_COMMERCIAL_RUNTIME_SDK_BUILD_METADATA}")
    set(SC_COMMERCIAL_RUNTIME_SDK_AVAILABLE ON)
    file(READ "${SC_COMMERCIAL_RUNTIME_SDK_HEADER}" SC_COMMERCIAL_RUNTIME_SDK_HEADER_TEXT)
    if(NOT SC_COMMERCIAL_RUNTIME_SDK_HEADER_TEXT MATCHES
       "sc_commercial_device_proof_signing_message_v1" OR
       NOT SC_COMMERCIAL_RUNTIME_SDK_HEADER_TEXT MATCHES
       "sc_commercial_client_verify_cached_license_v2")
        message(FATAL_ERROR "commercial_runtime_sdk_v2_functions_missing")
    endif()
else()
    set(SC_COMMERCIAL_RUNTIME_SDK_AVAILABLE OFF)
    message(STATUS "commercial runtime SDK archive unavailable; legacy commercial composition only")
endif()
file(GLOB_RECURSE SC_CORE_INPUTS CONFIGURE_DEPENDS
    "${SC_REPO_ROOT}/core/src/*.rs"
    "${SC_REPO_ROOT}/core/include/*.h")
list(APPEND SC_CORE_INPUTS "${SC_REPO_ROOT}/core/Cargo.toml" "${SC_REPO_ROOT}/core/Cargo.lock")

add_custom_command(
    OUTPUT "${SC_CORE_ARCHIVE}"
    COMMAND "${CMAKE_COMMAND}" -E env
        "SC_CORE_FFI_OUTPUT_ROOT=${SC_CORE_FFI_OUTPUT_ROOT}"
        "SC_CORE_CARGO_TARGET_DIR=${SC_CORE_CARGO_TARGET_DIR}"
        # The Rust target is a staticlib with no C build dependency. The pinned Rust toolchain
        # creates its archive; the NDK compiler and archiver are authority only for the final JNI
        # shared-library link below and must not become ambient release-builder overrides.
        bash "${SC_REPO_ROOT}/tools/build-core-ffi.sh"
            --target aarch64-linux-android --profile ffi-release
            --variant "${SC_CORE_FFI_VARIANT}"
    DEPENDS ${SC_CORE_INPUTS} "${SC_REPO_ROOT}/tools/build-core-ffi.sh"
    WORKING_DIRECTORY "${SC_REPO_ROOT}"
    COMMENT "Building mandatory Android arm64 Rust wire archive"
    VERBATIM)
add_custom_target(superconnect_android_core_ffi DEPENDS "${SC_CORE_ARCHIVE}")

file(GLOB_RECURSE SC_COMMERCIAL_INPUTS CONFIGURE_DEPENDS
    "${SC_REPO_ROOT}/commercial/rust/src/*.rs"
    "${SC_REPO_ROOT}/commercial/include/*.h")
list(APPEND SC_COMMERCIAL_INPUTS
    "${SC_REPO_ROOT}/commercial/rust/Cargo.toml"
    "${SC_REPO_ROOT}/commercial/rust/Cargo.lock")
add_custom_command(
    OUTPUT "${SC_COMMERCIAL_ARCHIVE}"
    COMMAND "${CMAKE_COMMAND}" -E env
        "SC_COMMERCIAL_FFI_OUTPUT_ROOT=${SC_COMMERCIAL_FFI_OUTPUT_ROOT}"
        "SC_COMMERCIAL_CARGO_TARGET_DIR=${SC_COMMERCIAL_CARGO_TARGET_DIR}"
        zsh "${SC_REPO_ROOT}/tools/build-commercial-ffi.sh"
            --target aarch64-linux-android --profile ffi-release
    DEPENDS ${SC_COMMERCIAL_INPUTS} "${SC_REPO_ROOT}/tools/build-commercial-ffi.sh"
    WORKING_DIRECTORY "${SC_REPO_ROOT}"
    COMMENT "Building mandatory Android arm64 commercial verifier archive"
    VERBATIM)
add_custom_target(superconnect_android_commercial_ffi DEPENDS "${SC_COMMERCIAL_ARCHIVE}")

add_library(superconnect_core STATIC IMPORTED GLOBAL)
set_target_properties(superconnect_core PROPERTIES IMPORTED_LOCATION "${SC_CORE_ARCHIVE}")
add_library(superconnect_commercial STATIC IMPORTED GLOBAL)
set_target_properties(superconnect_commercial PROPERTIES IMPORTED_LOCATION "${SC_COMMERCIAL_ARCHIVE}")

set(SC_ANDROID_WIRE_SOURCES
    src/AndroidAdmissionBridge.cpp
    src/AndroidAdmissionJni.cpp
    src/AndroidAuthBridge.cpp
    src/AndroidAuthJni.cpp
    src/AndroidCapabilityBridge.cpp
    src/AndroidCapabilityJni.cpp
    src/AndroidCapabilityIntentV2Bridge.cpp
    src/AndroidCapabilityIntentV2Jni.cpp
    src/AndroidCommercialJni.cpp
    src/AndroidCoreAbiObserver.cpp
    src/AndroidInputOwnershipBridge.cpp
    src/AndroidInputOwnershipJni.cpp
    src/AndroidListenerLifecycleBridge.cpp
    src/AndroidListenerLifecycleJni.cpp
    src/AndroidReceiverProgressBridge.cpp
    src/AndroidReceiverProgressJni.cpp
    src/AndroidReceiverPresentationBridge.cpp
    src/AndroidReceiverPresentationJni.cpp
    src/AndroidMediaReceiverRecoveryBridge.cpp
    src/AndroidMediaReceiverRecoveryJni.cpp
    src/AndroidSessionBridge.cpp
    src/AndroidSessionControlJni.cpp
    src/AndroidSessionJni.cpp
    src/AndroidWireBridge.cpp
    src/AndroidWireJni.cpp)
list(APPEND SC_ANDROID_WIRE_SOURCES
    src/AndroidSourceLifecycleBridge.cpp
    src/AndroidSourceLifecycleJni.cpp
    src/AndroidStandardSourceSessionMarker.cpp
    src/AndroidStandardSourceConnectionRecoveryBridge.cpp
    src/AndroidStandardSourceConnectionRecoveryJni.cpp
    src/AndroidStandardSourceMediaLedgerBridge.cpp
    src/AndroidStandardSourceMediaLedgerJni.cpp
    src/AndroidStandardSourceMediaRecoveryBridge.cpp
    src/AndroidStandardSourceMediaRecoveryJni.cpp)
if(SC_COMMERCIAL_RUNTIME_SDK_AVAILABLE)
    list(APPEND SC_ANDROID_WIRE_SOURCES src/AndroidCommercialRuntimeJni.cpp)
    add_library(superconnect_commercial_runtime_sdk STATIC IMPORTED GLOBAL)
    set_target_properties(superconnect_commercial_runtime_sdk PROPERTIES
        IMPORTED_LOCATION "${SC_COMMERCIAL_RUNTIME_SDK_ARCHIVE}")
endif()
add_library(superconnect_wire SHARED ${SC_ANDROID_WIRE_SOURCES})
add_dependencies(superconnect_wire superconnect_android_core_ffi superconnect_android_commercial_ffi)
target_compile_features(superconnect_wire PRIVATE cxx_std_17)
target_compile_options(superconnect_wire PRIVATE -Wall -Wextra -Werror -fvisibility=hidden)
target_link_options(superconnect_wire PRIVATE
    "LINKER:--no-undefined"
    # Freeze the observer and its canonical six-function roots in the final member.
    "LINKER:--undefined=sc_android_core_abi_observe_fd_v1"
    "LINKER:--undefined=sc_core_abi_version_v1"
    "LINKER:--undefined=sc_core_abi_identity_v1"
    "LINKER:--undefined=sc_input_encode_v1"
    "LINKER:--undefined=sc_input_decode_v1"
    "LINKER:--undefined=sc_input_sequenced_encode_v1"
    "LINKER:--undefined=sc_input_sequenced_decode_v1"
    "LINKER:--undefined=sc_capability_intent_wire_encode_v2"
    "LINKER:--undefined=sc_capability_intent_wire_decode_v2"
    "LINKER:--undefined=sc_capability_intent_profile_wire_encode_v2"
    "LINKER:--undefined=sc_capability_intent_profile_wire_decode_v2"
    "LINKER:--undefined=sc_secure_connection_new_v1"
    "LINKER:--undefined=sc_secure_connection_free_v1"
    "LINKER:--undefined=sc_secure_connection_observe_record_version_v1"
    "LINKER:--undefined=sc_secure_connection_apply_session_v1"
    "LINKER:--undefined=sc_secure_connection_record_material_prepared_v1"
    "LINKER:--undefined=sc_secure_connection_records_activated_v1"
    "LINKER:--undefined=sc_secure_connection_pop_effect_v1"
    "LINKER:--undefined=sc_secure_connection_snapshot_v1"
    "LINKER:--undefined=sc_secure_connection_seal_frame_v1"
    "LINKER:--undefined=sc_secure_connection_push_v1"
    "LINKER:--undefined=sc_secure_connection_next_inbound_v1"
    "LINKER:--undefined=sc_secure_connection_consume_inbound_v1"
    "LINKER:--undefined=sc_media_recovery_new_v1"
    "LINKER:--undefined=sc_media_recovery_free_v1"
    "LINKER:--undefined=sc_media_recovery_apply_v1"
    "LINKER:--undefined=sc_media_recovery_snapshot_v1"
    "LINKER:--undefined=sc_media_recovery_wire_encode_v1"
    "LINKER:--undefined=sc_media_recovery_wire_decode_v1"
    "LINKER:--undefined=sc_media_receiver_new_v1"
    "LINKER:--undefined=sc_media_receiver_free_v1"
    "LINKER:--undefined=sc_media_receiver_apply_v1")
target_link_options(superconnect_wire PRIVATE
    "LINKER:--undefined=sc_commercial_grant_verify_v1")
target_include_directories(superconnect_wire PRIVATE include "${SC_REPO_ROOT}/core/include"
    "${SC_REPO_ROOT}/commercial/include")
target_link_libraries(superconnect_wire PRIVATE superconnect_core superconnect_commercial)
if(SC_COMMERCIAL_RUNTIME_SDK_AVAILABLE)
    add_dependencies(superconnect_wire superconnect_commercial_runtime_sdk)
    target_include_directories(superconnect_wire PRIVATE
        "${SC_COMMERCIAL_RUNTIME_SDK_ROOT}/include")
    target_link_libraries(superconnect_wire PRIVATE superconnect_commercial_runtime_sdk)
    target_compile_definitions(superconnect_wire PRIVATE
        SC_COMMERCIAL_RUNTIME_SDK_HAS_PROOF_HELPER=1)
    target_link_options(superconnect_wire PRIVATE
        "LINKER:--undefined=sc_commercial_sdk_abi_version_v1"
        "LINKER:--undefined=sc_commercial_client_create_v1"
        "LINKER:--undefined=sc_commercial_client_perform_v1"
        "LINKER:--undefined=sc_commercial_client_accept_runtime_resume_v1"
        "LINKER:--undefined=sc_commercial_client_accept_device_proof_v1"
        "LINKER:--undefined=sc_commercial_bytes_free_v1"
        "LINKER:--undefined=sc_commercial_client_destroy_v1")
    target_link_options(superconnect_wire PRIVATE
        "LINKER:--undefined=sc_commercial_device_proof_signing_message_v1"
        "LINKER:--undefined=sc_commercial_client_verify_cached_license_v2")
endif()
