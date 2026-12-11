cmake_minimum_required(VERSION 3.24)

if(NOT DEFINED SUPERCONNECT_POWERSHELL_EXECUTABLE OR NOT DEFINED ARTIFACT_GATE)
    message(FATAL_ERROR "windows_removed_code_map_fixture_missing_input")
endif()

set(fixture_dir "${CMAKE_CURRENT_BINARY_DIR}/removed-code-link-map-fixture")
file(REMOVE_RECURSE "${fixture_dir}")
file(MAKE_DIRECTORY "${fixture_dir}")
set(clean_map "${fixture_dir}/clean.map")
set(contaminated_map "${fixture_dir}/contaminated.map")
file(STRINGS "${CMAKE_CURRENT_LIST_DIR}/removed_core_abi_forbid_tokens.txt" removed_symbols)
set(clean_symbols "")
foreach(symbol IN LISTS removed_symbols)
    string(APPEND clean_symbols "${symbol}_v1 my_${symbol} ")
endforeach()
file(WRITE "${clean_map}" "superconnect canonical production objects ${clean_symbols}\n")
set(gate_command "${SUPERCONNECT_POWERSHELL_EXECUTABLE}"
    -NoProfile -ExecutionPolicy Bypass -File "${ARTIFACT_GATE}"
    -StandardExe fixture-standard.exe
    -RemovedCodeEvidenceOnly
    -EvidenceOnlyFixtureContract superconnect.windows.removed-code-map-fixture.v1)
execute_process(COMMAND ${gate_command} -StandardMap "${clean_map}"
    RESULT_VARIABLE clean_result ERROR_VARIABLE clean_error)
if(NOT clean_result EQUAL 0)
    message(FATAL_ERROR "windows_removed_code_clean_map_rejected:${clean_error}")
endif()
foreach(symbol IN LISTS removed_symbols)
    file(WRITE "${contaminated_map}" "${symbol}\n")
    execute_process(COMMAND ${gate_command} -StandardMap "${contaminated_map}"
        RESULT_VARIABLE contaminated_result
        OUTPUT_VARIABLE contaminated_output ERROR_VARIABLE contaminated_error)
    string(APPEND contaminated_output "\n${contaminated_error}")
    set(expected_rejection
        "final artifact evidence contains removed compatibility symbol ${symbol}")
    string(REGEX REPLACE "[ \t\r\n]+" "" normalized_contaminated_output
        "${contaminated_output}")
    string(REGEX REPLACE "[ \t\r\n]+" "" normalized_expected_rejection
        "${expected_rejection}")
    string(FIND "${normalized_contaminated_output}"
        "${normalized_expected_rejection}"
        detected_offset)
    if(contaminated_result EQUAL 0 OR detected_offset EQUAL -1)
        message(FATAL_ERROR "windows_removed_code_contaminated_map_not_rejected:${symbol}")
    endif()
endforeach()
file(REMOVE_RECURSE "${fixture_dir}")

message(STATUS "ok: production link-map scanner rejects every inserted removed-code token")
