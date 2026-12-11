cmake_minimum_required(VERSION 3.24)

if(NOT DEFINED SUPERCONNECT_WINDOWS_SOURCE_DIR
   OR NOT DEFINED SUPERCONNECT_WINDOWS_FIXTURE_BINARY_DIR)
    message(FATAL_ERROR "windows_release_core_symbol_fixture_missing_paths")
endif()

set(module_file "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/cmake/ReleaseCoreSymbols.cmake")
set(canonical_file "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/release_core_symbols.txt")
set(artifact_gate "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/tests/check_product_artifacts.ps1")
set(product_fixture "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/tests/product_composition_fixture.cmake")
set(validator "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/tests/validate_release_core_symbols.cmake")

include("${module_file}")
superconnect_read_release_core_symbols(
    "${canonical_file}" canonical_symbols canonical_count)
if(canonical_count LESS 1)
    message(FATAL_ERROR "windows_release_core_symbol_fixture_empty")
endif()
list(GET canonical_symbols 0 first_symbol)

file(READ "${module_file}" module_contents)
file(READ "${artifact_gate}" artifact_contents)
if(NOT artifact_contents MATCHES "Read-Dumpbin-ExportNames"
   OR NOT artifact_contents MATCHES "exportNames.Contains")
    message(FATAL_ERROR "windows_release_core_symbol_artifact_gate_lacks_pe_export_check")
endif()
file(READ "${product_fixture}" product_fixture_contents)

file(REMOVE_RECURSE "${SUPERCONNECT_WINDOWS_FIXTURE_BINARY_DIR}")
file(MAKE_DIRECTORY "${SUPERCONNECT_WINDOWS_FIXTURE_BINARY_DIR}")
file(READ "${canonical_file}" canonical_contents)
string(REGEX REPLACE "[\r\n]+$" "" canonical_without_trailing "${canonical_contents}")

function(expect_validator_failure fixture_name fixture_contents expected_error)
    set(fixture_file
        "${SUPERCONNECT_WINDOWS_FIXTURE_BINARY_DIR}/${fixture_name}.txt")
    file(WRITE "${fixture_file}" "${fixture_contents}")
    execute_process(
        COMMAND "${CMAKE_COMMAND}"
            "-DSUPERCONNECT_RELEASE_CORE_SYMBOLS_MODULE=${module_file}"
            "-DSUPERCONNECT_RELEASE_CORE_SYMBOLS_FILE=${fixture_file}"
            -P "${validator}"
        RESULT_VARIABLE result
        OUTPUT_VARIABLE output
        ERROR_VARIABLE error
    )
    if(result EQUAL 0)
        message(FATAL_ERROR "windows_release_core_symbol_fixture_accepted_${fixture_name}")
    endif()
    string(FIND "${output}${error}" "${expected_error}" error_offset)
    if(error_offset EQUAL -1)
        message(FATAL_ERROR
            "windows_release_core_symbol_fixture_wrong_${fixture_name}_error:${output}${error}")
    endif()
endfunction()

expect_validator_failure(
    duplicate "${canonical_without_trailing}\n${first_symbol}\n"
    windows_release_core_symbol_contract_duplicate)
expect_validator_failure(
    invalid "${canonical_without_trailing}\nsc_INVALID\n"
    windows_release_core_symbol_contract_invalid)
expect_validator_failure(
    blank "${canonical_without_trailing}\n\n"
    windows_release_core_symbol_contract_blank_line)

message(STATUS "ok: canonical release symbol derivation and negative mutations verified (${canonical_count})")
