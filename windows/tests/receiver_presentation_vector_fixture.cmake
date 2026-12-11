if(NOT DEFINED NODE_EXECUTABLE OR NOT DEFINED GENERATOR
   OR NOT DEFINED EXPECTED OR NOT DEFINED OUTPUT)
    message(FATAL_ERROR "windows_receiver_presentation_vector_fixture_missing_paths")
endif()

execute_process(
    COMMAND "${NODE_EXECUTABLE}" "${GENERATOR}" "${OUTPUT}"
    RESULT_VARIABLE generate_status
)
if(NOT generate_status EQUAL 0)
    message(FATAL_ERROR
        "windows_receiver_presentation_vector_generation_failed:${generate_status}")
endif()

execute_process(
    COMMAND "${CMAKE_COMMAND}" -E compare_files "${EXPECTED}" "${OUTPUT}"
    RESULT_VARIABLE compare_status
)
if(NOT compare_status EQUAL 0)
    message(FATAL_ERROR "windows_receiver_presentation_vectors_are_stale")
endif()

message(STATUS "ok: Windows active adapter replays current shared receiver presentation vectors")
