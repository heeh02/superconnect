cmake_minimum_required(VERSION 3.24)

if(NOT DEFINED SUPERCONNECT_WINDOWS_SOURCE_DIR)
    message(FATAL_ERROR "windows_core_abi_observer_fixture_missing_source")
endif()

set(root "${SUPERCONNECT_WINDOWS_SOURCE_DIR}")
set(main "${root}/src/win/windows_product_main.cpp")
set(observer "${root}/src/win/windows_core_abi_observer.cpp")
set(observer_header "${root}/src/win/windows_core_abi_observer.hpp")
set(parser "${root}/src/win/core_abi_observer_command.hpp")
set(parser_test "${root}/tests/core_abi_observer_command_tests.cpp")
set(product_gate "${root}/tests/check_core_abi_observer_products.ps1")
set(public_observer "${root}/../core/include/superconnect_core_abi_observer_v1.h")
set(oracle "${root}/../tools/core_abi_behavior_evidence.py")
set(vector "${root}/../qa/contracts/core-abi-behavior-v1.vector.json")
set(cmake_file "${root}/CMakeLists.txt")
set(workflow "${root}/../.github/workflows/ci.yml")
set(workflow_fixture "${root}/../tools/tests/check-ci-workflow-fixture.rb")

foreach(required IN ITEMS
        "${main}" "${observer}" "${observer_header}" "${parser}" "${parser_test}"
        "${product_gate}" "${public_observer}" "${oracle}" "${vector}"
        "${cmake_file}" "${workflow}" "${workflow_fixture}")
    if(NOT EXISTS "${required}")
        message(FATAL_ERROR "windows_core_abi_observer_missing_file:${required}")
    endif()
endforeach()

file(READ "${main}" main_contents)
string(FIND "${main_contents}" "int WINAPI wWinMain" entry_offset)
string(FIND "${main_contents}" "observe_core_abi_if_requested_v1()" branch_offset)
foreach(side_effect IN ITEMS
        "SetProcessDpiAwarenessContext" "CoInitializeEx" "RegisterClassW"
        "CreateWindowExW" "ShowWindow")
    string(FIND "${main_contents}" "${side_effect}" side_effect_offset)
    if(entry_offset EQUAL -1 OR branch_offset EQUAL -1
       OR side_effect_offset EQUAL -1 OR branch_offset LESS entry_offset
       OR NOT branch_offset LESS side_effect_offset)
        message(FATAL_ERROR
            "windows_core_abi_observer_not_before_side_effect:${side_effect}")
    endif()
endforeach()

file(READ "${observer}" observer_contents)
foreach(required IN ITEMS
        "CommandLineToArgvW" "parse_core_abi_observer_command"
        "ScCoreAbiObserverFunctionsV1" "sc_core_abi_version_v1"
        "sc_core_abi_identity_v1" "sc_input_encode_v1" "sc_input_decode_v1"
        "sc_input_sequenced_encode_v1" "sc_input_sequenced_decode_v1"
        "sc_core_abi_observer_write_json_v1" "CREATE_NEW" "_commit"
        "MoveFileExW" "MOVEFILE_REPLACE_EXISTING" "MOVEFILE_WRITE_THROUGH")
    string(FIND "${observer_contents}" "${required}" required_offset)
    if(required_offset EQUAL -1)
        message(FATAL_ERROR "windows_core_abi_observer_missing_contract:${required}")
    endif()
endforeach()
foreach(forbidden IN ITEMS
        "SetProcessDpiAwarenessContext" "CoInitializeEx"
        "windows_product_composition" "RustReceiverPresentation"
        "RegisterClassW" "CreateWindowExW" "WindowsReceiverServer" "8888")
    string(FIND "${observer_contents}" "${forbidden}" forbidden_offset)
    if(NOT forbidden_offset EQUAL -1)
        message(FATAL_ERROR "windows_core_abi_observer_has_side_effect:${forbidden}")
    endif()
endforeach()

file(READ "${parser}" parser_contents)
foreach(required IN ITEMS
        "--superconnect-core-abi-observe-v1" "starts_with"
        "CoreAbiObserverCommandKind::malformed")
    string(FIND "${parser_contents}" "${required}" required_offset)
    if(required_offset EQUAL -1)
        message(FATAL_ERROR "windows_core_abi_observer_parser_missing:${required}")
    endif()
endforeach()

file(READ "${cmake_file}" cmake_contents)
string(FIND "${cmake_contents}" "function(add_superconnect_windows_product" product_offset)
string(FIND "${cmake_contents}" "src/win/windows_core_abi_observer.cpp" observer_offset)
if(product_offset EQUAL -1 OR observer_offset EQUAL -1 OR observer_offset LESS product_offset)
    message(FATAL_ERROR "windows_core_abi_observer_not_product_only")
endif()
string(SUBSTRING "${cmake_contents}" ${product_offset} -1 product_tail)
string(FIND "${product_tail}" "endfunction()" product_end_offset)
string(FIND "${product_tail}" "src/win/windows_core_abi_observer.cpp" product_observer_offset)
string(REGEX MATCHALL "src/win/windows_core_abi_observer\\.cpp"
    observer_source_occurrences "${cmake_contents}")
list(LENGTH observer_source_occurrences observer_source_count)
if(product_end_offset EQUAL -1 OR product_observer_offset EQUAL -1
   OR NOT product_observer_offset LESS product_end_offset
   OR NOT observer_source_count EQUAL 1)
    message(FATAL_ERROR "windows_core_abi_observer_compatibility_can_impersonate_product")
endif()
foreach(required IN ITEMS
        "superconnect_windows_core_abi_observer_command_tests"
        "core_abi_observer_product_fixture.cmake"
        "check_core_abi_observer_products.ps1"
        "$<TARGET_FILE:superconnect_windows_standard>")
    string(FIND "${cmake_contents}" "${required}" required_offset)
    if(required_offset EQUAL -1)
        message(FATAL_ERROR "windows_core_abi_observer_cmake_missing:${required}")
    endif()
endforeach()

file(READ "${product_gate}" gate_contents)
foreach(required IN ITEMS
        "--superconnect-core-abi-observe-v1" "WaitForExit" "MainWindowHandle"
        "$mainWindow = $process.MainWindowHandle" "if ($null -eq $mainWindow)"
        "if ($process.WaitForExit(0)) { break }" "if ($mainWindow -ne [IntPtr]::Zero)"
        "live process window state is unavailable" "created a GUI window"
        "Get-FileHash" "verify-probe" "--platform" "windows"
        "--architecture" "x86_64" "superconnect.exe"
        "physical Standard product output")
    string(FIND "${gate_contents}" "${required}" required_offset)
    if(required_offset EQUAL -1)
        message(FATAL_ERROR "windows_core_abi_observer_gate_missing:${required}")
    endif()
endforeach()
foreach(forbidden IN ITEMS "Authenticode" "signtool" "release manifest")
    string(TOLOWER "${forbidden}" forbidden_lower)
    string(TOLOWER "${gate_contents}" gate_lower)
    string(FIND "${gate_lower}" "${forbidden_lower}" forbidden_offset)
    if(NOT forbidden_offset EQUAL -1)
        message(FATAL_ERROR "windows_core_abi_observer_gate_overclaims:${forbidden}")
    endif()
endforeach()

file(READ "${workflow}" workflow_contents)
file(READ "${workflow_fixture}" workflow_fixture_contents)
foreach(contents IN ITEMS "${workflow_contents}" "${workflow_fixture_contents}")
    string(FIND "${contents}" "windows/tests/check_core_abi_observer_products.ps1" gate_offset)
    if(gate_offset EQUAL -1)
        message(FATAL_ERROR "windows_core_abi_observer_ci_gate_missing")
    endif()
endforeach()

message(STATUS
    "ok: portable Windows product-only Core ABI observer source wiring")
