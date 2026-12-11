cmake_minimum_required(VERSION 3.24)

if(NOT DEFINED NODE_EXECUTABLE OR NOT DEFINED GENERATOR
   OR NOT DEFINED EXPECTED OR NOT DEFINED OUTPUT)
    message(FATAL_ERROR "windows_listener_vector_fixture_missing_input")
endif()

execute_process(
    COMMAND "${NODE_EXECUTABLE}" "${GENERATOR}" "${OUTPUT}"
    RESULT_VARIABLE generate_status
    OUTPUT_VARIABLE generate_stdout
    ERROR_VARIABLE generate_stderr
)
if(NOT generate_status EQUAL 0)
    message(FATAL_ERROR
        "windows_listener_vector_generation_failed:\n${generate_stdout}\n${generate_stderr}")
endif()
execute_process(
    COMMAND "${CMAKE_COMMAND}" -E compare_files "${EXPECTED}" "${OUTPUT}"
    RESULT_VARIABLE compare_status
)
if(NOT compare_status EQUAL 0)
    message(FATAL_ERROR "windows_listener_vectors_are_stale")
endif()
