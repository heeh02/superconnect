cmake_minimum_required(VERSION 3.24)

if(NOT DEFINED SUPERCONNECT_WINDOWS_SOURCE_DIR)
    message(FATAL_ERROR "windows_intent_v2_product_fixture_missing_source")
endif()

function(scan_intent_codec_authority source_root)
    file(STRINGS "${source_root}/tests/capability_intent_codec_forbid_tokens.txt"
        scan_forbidden_tokens)
    file(GLOB_RECURSE production_sources LIST_DIRECTORIES false "${source_root}/src/*")
    list(APPEND production_sources "${source_root}/CMakeLists.txt")
    foreach(source_file IN LISTS production_sources)
        file(READ "${source_file}" source_contents)
        foreach(forbidden IN LISTS scan_forbidden_tokens)
            string(FIND "${source_contents}" "${forbidden}" offset)
            if(NOT offset EQUAL -1)
                message(FATAL_ERROR
                    "windows_intent_codec_authority_returned:${source_file}:${forbidden}")
            endif()
        endforeach()
    endforeach()
endfunction()

if(SUPERCONNECT_CODEC_SCAN_ONLY)
    scan_intent_codec_authority("${SUPERCONNECT_WINDOWS_SOURCE_DIR}")
    return()
endif()

foreach(removed IN ITEMS
        src/core/capability_intent_v2_wire.cpp
        src/core/capability_intent_v2_wire_parser.cpp
        src/core/capability_intent_v2_wire_parser.hpp
        src/core/capability_intent_profile_v2_wire.cpp
        src/core/capability_intent_profile_v2_wire_parser.cpp
        src/core/capability_intent_profile_v2_wire_parser.hpp)
    if(EXISTS "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/${removed}")
        message(FATAL_ERROR "windows_intent_codec_removed_source_returned:${removed}")
    endif()
endforeach()

set(adapter "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/core/capability_intent_v2_ffi_adapter.cpp")
set(forbid_file "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/tests/capability_intent_codec_forbid_tokens.txt")
file(STRINGS "${forbid_file}" forbidden_tokens)
set(expected_tokens
    capability_intent_v2_wire_parser capability_intent_profile_v2_wire_parser
    superconnect_windows_capability_intent_v2_wire_shadow
    superconnect_windows_capability_intent_profile_v2_wire_shadow
    parse_flat_intent_object parse_flat_profile_object FlatObjectParser
    FlatProfileObjectParser append_text_field)
if(NOT "${forbidden_tokens}" STREQUAL "${expected_tokens}")
    message(FATAL_ERROR "windows_intent_codec_forbid_token_set_changed")
endif()
list(GET forbidden_tokens 5 inserted_token)
scan_intent_codec_authority("${SUPERCONNECT_WINDOWS_SOURCE_DIR}")

set(scanner_fixture_root
    "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/../.build/windows-intent-codec-source-scan-fixture")
file(REMOVE_RECURSE "${scanner_fixture_root}")
file(MAKE_DIRECTORY "${scanner_fixture_root}/tests")
file(COPY "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src" DESTINATION "${scanner_fixture_root}")
file(COPY "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/CMakeLists.txt"
    DESTINATION "${scanner_fixture_root}")
file(COPY "${forbid_file}" DESTINATION "${scanner_fixture_root}/tests")
file(APPEND "${scanner_fixture_root}/src/core/control_json.cpp"
    "\n// ${inserted_token}\n")
execute_process(COMMAND "${CMAKE_COMMAND}"
        "-DSUPERCONNECT_WINDOWS_SOURCE_DIR=${scanner_fixture_root}"
        -DSUPERCONNECT_CODEC_SCAN_ONLY=ON -P "${CMAKE_CURRENT_LIST_FILE}"
    RESULT_VARIABLE contaminated_result ERROR_VARIABLE contaminated_error)
file(REMOVE_RECURSE "${scanner_fixture_root}")
if(contaminated_result EQUAL 0 OR NOT contaminated_error MATCHES
        "windows_intent_codec_authority_returned:[^\n]*:${inserted_token}")
    message(FATAL_ERROR "windows_intent_codec_real_scanner_insert_one_not_detected")
endif()

file(READ "${adapter}" adapter_source)
set(active_source "${adapter_source}")
foreach(active_file IN ITEMS CMakeLists.txt src/core/receiver_session_capability_intent_v2.cpp
        src/core/rust_capability.cpp src/product/windows_product_composition.hpp
        src/win/receiver_main.cpp src/win/windows_receiver_runtime.cpp)
    file(READ "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/${active_file}" source_contents)
    string(APPEND active_source "\n${source_contents}")
endforeach()
foreach(required IN ITEMS
        "src/core/capability_intent_v2_ffi_adapter.cpp"
        sc_capability_intent_wire_encode_v2 sc_capability_intent_wire_decode_v2
        sc_capability_intent_profile_wire_encode_v2
        sc_capability_intent_profile_wire_decode_v2
        decode_capability_intent_profile_v2 encode_capability_intent_profile_v2
        decode_capability_intent_v2_wire encode_capability_intent_v2_wire
        sc_capability_intent_negotiation_new_v2 sc_capability_intent_negotiation_apply_v2
        sc_capability_intent_negotiation_snapshot_v2 sc_capability_intent_negotiation_free_v2
        capabilityIntentProductProfile "composition.capabilityIntentProductProfile" "catch (...)")
    string(FIND "${active_source}" "${required}" offset)
    if(offset EQUAL -1)
        message(FATAL_ERROR "windows_intent_v2_active_adapter_missing:${required}")
    endif()
endforeach()

message(STATUS "ok: Windows capability intent codecs route only through canonical Rust ABI")
