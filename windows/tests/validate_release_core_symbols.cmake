cmake_minimum_required(VERSION 3.24)

if(NOT DEFINED SUPERCONNECT_RELEASE_CORE_SYMBOLS_MODULE
   OR NOT DEFINED SUPERCONNECT_RELEASE_CORE_SYMBOLS_FILE)
    message(FATAL_ERROR "windows_release_core_symbol_validator_missing_paths")
endif()

include("${SUPERCONNECT_RELEASE_CORE_SYMBOLS_MODULE}")
superconnect_read_release_core_symbols(
    "${SUPERCONNECT_RELEASE_CORE_SYMBOLS_FILE}" parsed_symbols parsed_count)
message(STATUS "ok: canonical release symbol allowlist parsed with ${parsed_count} symbols")
