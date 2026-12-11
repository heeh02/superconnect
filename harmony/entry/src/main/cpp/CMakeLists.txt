# Superconnect native module (HarmonyOS NEXT, compatible API 23+).
# DevEco generates/maintains the linkage when you add C++ to the module; this
# file lists the sources and the OH NDK libraries the decoder needs.
cmake_minimum_required(VERSION 3.5.0)
project(superconnect)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)

get_filename_component(SUPERCONNECT_REPOSITORY_ROOT
    "${CMAKE_CURRENT_LIST_DIR}/../../../../.." ABSOLUTE)
set(SUPERCONNECT_CORE_TARGET "aarch64-unknown-linux-ohos")
set(SUPERCONNECT_CORE_PROFILE "ffi-release")
set(SUPERCONNECT_CORE_OUTPUT_ROOT
    "${SUPERCONNECT_REPOSITORY_ROOT}/.build/core-ffi")
set(SUPERCONNECT_CORE_ARCHIVE
    "${SUPERCONNECT_CORE_OUTPUT_ROOT}/${SUPERCONNECT_CORE_TARGET}/${SUPERCONNECT_CORE_PROFILE}/libsuperconnect_core.a")
set(SUPERCONNECT_CORE_BUILD_SCRIPT
    "${SUPERCONNECT_REPOSITORY_ROOT}/tools/build-core-ffi.sh")
set(SUPERCONNECT_COMMERCIAL_OUTPUT_ROOT
    "${SUPERCONNECT_REPOSITORY_ROOT}/.build/commercial-ffi")
set(SUPERCONNECT_COMMERCIAL_ARCHIVE
    "${SUPERCONNECT_COMMERCIAL_OUTPUT_ROOT}/${SUPERCONNECT_CORE_TARGET}/${SUPERCONNECT_CORE_PROFILE}/libsuperconnect_commercial.a")
set(SUPERCONNECT_COMMERCIAL_BUILD_SCRIPT
    "${SUPERCONNECT_REPOSITORY_ROOT}/tools/build-commercial-ffi.sh")
set(SUPERCONNECT_CORE_ARCHIVE_MODE "build" CACHE STRING
    "Canonical Core source mode: build or verified-prebuilt")
set_property(CACHE SUPERCONNECT_CORE_ARCHIVE_MODE PROPERTY STRINGS
    build verified-prebuilt)

file(GLOB_RECURSE SUPERCONNECT_CORE_RUST_SOURCES
    "${SUPERCONNECT_REPOSITORY_ROOT}/core/src/*.rs")
if(SUPERCONNECT_CORE_ARCHIVE_MODE STREQUAL "build")
    add_custom_command(
        OUTPUT "${SUPERCONNECT_CORE_ARCHIVE}"
        COMMAND "${CMAKE_COMMAND}" -E env
            "SC_CORE_FFI_OUTPUT_ROOT=${SUPERCONNECT_CORE_OUTPUT_ROOT}"
            "${SUPERCONNECT_CORE_BUILD_SCRIPT}"
            --target "${SUPERCONNECT_CORE_TARGET}"
            --profile "${SUPERCONNECT_CORE_PROFILE}"
        DEPENDS
            "${SUPERCONNECT_CORE_BUILD_SCRIPT}"
            "${SUPERCONNECT_REPOSITORY_ROOT}/core/Cargo.toml"
            "${SUPERCONNECT_REPOSITORY_ROOT}/core/Cargo.lock"
            ${SUPERCONNECT_CORE_RUST_SOURCES}
        COMMENT "Building portable Rust core for HarmonyOS"
        VERBATIM
    )
    add_custom_target(superconnect_core_ohos_archive
        DEPENDS "${SUPERCONNECT_CORE_ARCHIVE}")
    file(GLOB_RECURSE SUPERCONNECT_COMMERCIAL_RUST_SOURCES
        "${SUPERCONNECT_REPOSITORY_ROOT}/commercial/rust/src/*.rs")
    add_custom_command(
        OUTPUT "${SUPERCONNECT_COMMERCIAL_ARCHIVE}"
        COMMAND "${CMAKE_COMMAND}" -E env
            "SC_COMMERCIAL_FFI_OUTPUT_ROOT=${SUPERCONNECT_COMMERCIAL_OUTPUT_ROOT}"
            zsh "${SUPERCONNECT_COMMERCIAL_BUILD_SCRIPT}"
            --target "${SUPERCONNECT_CORE_TARGET}"
            --profile "${SUPERCONNECT_CORE_PROFILE}"
        DEPENDS
            "${SUPERCONNECT_COMMERCIAL_BUILD_SCRIPT}"
            "${SUPERCONNECT_REPOSITORY_ROOT}/commercial/rust/Cargo.toml"
            "${SUPERCONNECT_REPOSITORY_ROOT}/commercial/rust/Cargo.lock"
            ${SUPERCONNECT_COMMERCIAL_RUST_SOURCES}
        COMMENT "Building commercial grant verifier for HarmonyOS"
        VERBATIM
    )
    add_custom_target(superconnect_commercial_ohos_archive
        DEPENDS "${SUPERCONNECT_COMMERCIAL_ARCHIVE}")
elseif(SUPERCONNECT_CORE_ARCHIVE_MODE STREQUAL "verified-prebuilt")
    set(SUPERCONNECT_CORE_ABI_MANIFEST
        "${SUPERCONNECT_CORE_OUTPUT_ROOT}/${SUPERCONNECT_CORE_TARGET}/${SUPERCONNECT_CORE_PROFILE}/core-abi-manifest-v1.json")
    set(SUPERCONNECT_CORE_RECEIPT
        "${SUPERCONNECT_CORE_OUTPUT_ROOT}/${SUPERCONNECT_CORE_TARGET}/${SUPERCONNECT_CORE_PROFILE}/core-ffi-receipt-v1.json")
    find_program(SUPERCONNECT_PYTHON3_EXECUTABLE NAMES python3 python REQUIRED)
    execute_process(
        COMMAND "${SUPERCONNECT_PYTHON3_EXECUTABLE}"
            "${SUPERCONNECT_REPOSITORY_ROOT}/tools/core_ffi_receipt.py" verify
            --archive "${SUPERCONNECT_CORE_ARCHIVE}"
            --abi-manifest "${SUPERCONNECT_CORE_ABI_MANIFEST}"
            --target "${SUPERCONNECT_CORE_TARGET}"
            --profile "${SUPERCONNECT_CORE_PROFILE}"
            --variant full
            --receipt "${SUPERCONNECT_CORE_RECEIPT}"
        RESULT_VARIABLE SUPERCONNECT_CORE_RECEIPT_STATUS
        OUTPUT_QUIET
        ERROR_QUIET
    )
    if(NOT SUPERCONNECT_CORE_RECEIPT_STATUS EQUAL 0)
        message(FATAL_ERROR "canonical prebuilt Core receipt verification failed")
    endif()
    add_custom_target(superconnect_core_ohos_archive)
    if(NOT EXISTS "${SUPERCONNECT_COMMERCIAL_ARCHIVE}")
        message(FATAL_ERROR "commercial verifier prebuilt archive missing")
    endif()
    add_custom_target(superconnect_commercial_ohos_archive)
else()
    message(FATAL_ERROR
        "SUPERCONNECT_CORE_ARCHIVE_MODE must be build or verified-prebuilt")
endif()
add_library(superconnect_core_ffi STATIC IMPORTED GLOBAL)
set_target_properties(superconnect_core_ffi PROPERTIES
    IMPORTED_LOCATION "${SUPERCONNECT_CORE_ARCHIVE}"
    INTERFACE_INCLUDE_DIRECTORIES "${SUPERCONNECT_REPOSITORY_ROOT}/core/include"
)
add_library(superconnect_commercial_ffi STATIC IMPORTED GLOBAL)
set_target_properties(superconnect_commercial_ffi PROPERTIES
    IMPORTED_LOCATION "${SUPERCONNECT_COMMERCIAL_ARCHIVE}"
    INTERFACE_INCLUDE_DIRECTORIES "${SUPERCONNECT_REPOSITORY_ROOT}/commercial/include"
)

add_library(superconnect SHARED
    CommercialGrantNapi.cpp
    CoreAbiObserverV1.cpp
    CoreAdmissionActiveBridge.cpp
    CoreAdmissionNapi.cpp
    CoreAuthActiveBridge.cpp
    CoreAuthNapi.cpp
    CoreCapabilityActiveBridge.cpp
    CoreCapabilityNapi.cpp
    CoreCapabilityIntentV2ActiveBridge.cpp
    CoreCapabilityIntentV2ActiveNapi.cpp
    CoreConnectionRecoveryActiveBridge.cpp
    CoreConnectionRecoveryNapi.cpp
    CoreListenerActiveBridge.cpp
    CoreListenerNapi.cpp
    CoreInputOwnershipActiveBridge.cpp
    CoreInputOwnershipNapi.cpp
    CoreMediaRecoveryActiveBridge.cpp
    CoreMediaRecoveryNapi.cpp
    CoreReceiverPresentationActiveBridge.cpp
    CoreReceiverPresentationNapi.cpp
    CoreReceiverProgressActiveBridge.cpp
    CoreReceiverProgressNapi.cpp
    CoreSecureConnectionActiveBridge.cpp
    CoreSecureConnectionNapi.cpp
    CoreSessionActiveBridge.cpp
    CoreSessionNapi.cpp
    CoreUdpVideoActiveBridge.cpp
    CoreUdpVideoNapi.cpp
    CoreWireActiveBridge.cpp
    CoreWireNapi.cpp
    DecoderEventNapi.cpp
    SourceCaptureBufferCopy.cpp
    SourceCaptureNapi.cpp
    SourceCaptureNapiEvents.cpp
    SourceKeyframeNapi.cpp
    SourceVideoEncoder.cpp
    SourceVideoSealNapi.cpp
    napi_init.cpp
    video_decoder.cpp
    video_decoder_lifecycle.cpp
    video_decoder_pipeline.cpp
)
add_dependencies(superconnect superconnect_core_ohos_archive superconnect_commercial_ohos_archive)

# Keep canonical public entry points independent of Rust codegen-unit layout.
target_link_options(superconnect PRIVATE
    "LINKER:--exclude-libs=libc++_static.a:libc++abi.a"
    "LINKER:--undefined=sc_harmony_core_abi_observe_fd_v1"
    "LINKER:--undefined=sc_core_abi_version_v1"
    "LINKER:--undefined=sc_core_abi_identity_v1"
    "LINKER:--undefined=sc_input_encode_v1"
    "LINKER:--undefined=sc_input_decode_v1"
    "LINKER:--undefined=sc_input_sequenced_encode_v1"
    "LINKER:--undefined=sc_input_sequenced_decode_v1"
    "LINKER:--undefined=sc_video_meta_encode_v1"
    "LINKER:--undefined=sc_capability_intent_wire_encode_v2"
    "LINKER:--undefined=sc_capability_intent_wire_decode_v2"
    "LINKER:--undefined=sc_capability_intent_profile_wire_encode_v2"
    "LINKER:--undefined=sc_capability_intent_profile_wire_decode_v2"
    "LINKER:--undefined=sc_harmony_connection_recovery_active_marker_v1"
    "LINKER:--undefined=sc_connection_recovery_new_v1"
    "LINKER:--undefined=sc_connection_recovery_free_v1"
    "LINKER:--undefined=sc_connection_recovery_apply_v1"
    "LINKER:--undefined=sc_connection_recovery_snapshot_v1"
    "LINKER:--undefined=sc_harmony_secure_connection_active_marker_v1"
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
    "LINKER:--undefined=sc_udp_video_packetize_v1"
    "LINKER:--undefined=sc_udp_video_packet_batch_count_v1"
    "LINKER:--undefined=sc_udp_video_packet_batch_get_v1"
    "LINKER:--undefined=sc_udp_video_packet_batch_free_v1"
    "LINKER:--undefined=sc_udp_video_packet_parse_v1"
    "LINKER:--undefined=sc_udp_video_probe_encode_v1"
    "LINKER:--undefined=sc_udp_video_probe_decode_v1"
    "LINKER:--undefined=sc_udp_video_reassembler_new_v1"
    "LINKER:--undefined=sc_udp_video_reassembler_free_v1"
    "LINKER:--undefined=sc_udp_video_reassembler_reset_v1"
    "LINKER:--undefined=sc_udp_video_reassembler_prepare_epoch_v1"
    "LINKER:--undefined=sc_udp_video_reassembler_activate_epoch_v1"
    "LINKER:--undefined=sc_udp_video_reassembler_ingest_v1"
    "LINKER:--undefined=sc_udp_video_reassembler_next_frame_v1"
    "LINKER:--undefined=sc_udp_video_reassembler_state_v1")
target_link_options(superconnect PRIVATE
    "LINKER:--undefined=sc_commercial_grant_verify_v1")

target_link_libraries(superconnect PUBLIC
    superconnect_core_ffi
    superconnect_commercial_ffi
    libace_napi.z.so          # napi
    libace_ndk.z.so           # XComponent (OH_NativeXComponent)
    libnative_window.so       # OHNativeWindow
    libnative_buffer.so       # RGBA screen-buffer map/unmap
    libnative_media_codecbase.so
    libnative_media_core.so   # OH_AVBuffer / OH_AVFormat
    libnative_media_venc.so   # public RGBA -> H.264 encoder
    libnative_avscreen_capture.so # user-consented RGBA screen capture
    libnative_media_vdec.so   # OH_VideoDecoder
    libhilog_ndk.z.so
)
