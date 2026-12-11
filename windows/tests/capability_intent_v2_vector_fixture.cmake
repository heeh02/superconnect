cmake_minimum_required(VERSION 3.24)

if(NOT DEFINED CODEC_EXECUTABLE OR NOT DEFINED VECTOR_FILE)
    message(FATAL_ERROR "windows_intent_v2_vector_fixture_missing_paths")
endif()
if(NOT EXISTS "${CODEC_EXECUTABLE}" OR NOT EXISTS "${VECTOR_FILE}")
    message(FATAL_ERROR "windows_intent_v2_vector_fixture_missing_input")
endif()

file(READ "${VECTOR_FILE}" vectors)
string(JSON schema_version GET "${vectors}" schemaVersion)
string(JSON wire_type GET "${vectors}" wireType)
string(JSON negotiation_version GET "${vectors}" negotiationVersion)
if(NOT schema_version STREQUAL "1"
   OR NOT wire_type STREQUAL "capability_intent_v2"
   OR NOT negotiation_version STREQUAL "2")
    message(FATAL_ERROR "windows_intent_v2_vector_contract_drift")
endif()

function(run_codec)
    execute_process(
        COMMAND "${CODEC_EXECUTABLE}" ${ARGN}
        RESULT_VARIABLE result
        OUTPUT_VARIABLE output
        ERROR_VARIABLE error
    )
    if(NOT result EQUAL 0)
        string(JOIN " " command ${ARGN})
        message(FATAL_ERROR
            "windows_intent_v2_vector_failed:${command}\n${output}${error}")
    endif()
endfunction()

string(JSON valid_count LENGTH "${vectors}" validVectors)
if(valid_count LESS 1)
    message(FATAL_ERROR "windows_intent_v2_vectors_have_no_valid_cases")
endif()
math(EXPR valid_last "${valid_count} - 1")
foreach(index RANGE 0 ${valid_last})
    string(JSON name GET "${vectors}" validVectors ${index} name)
    string(JSON json GET "${vectors}" validVectors ${index} canonicalJson)
    foreach(field IN ITEMS kind generation offererRole selectorRole localRole sourceTopology
            sinkPresentation inputPolicy transportPreference topology)
        string(JSON expected_${field} GET
            "${vectors}" validVectors ${index} expected ${field})
    endforeach()
    run_codec(valid "${name}" "${json}"
        "${expected_kind}" "${expected_generation}"
        "${expected_offererRole}" "${expected_selectorRole}" "${expected_localRole}"
        "${expected_sourceTopology}" "${expected_sinkPresentation}"
        "${expected_inputPolicy}" "${expected_transportPreference}" "${expected_topology}")
endforeach()

string(JSON invalid_count LENGTH "${vectors}" invalidVectors)
if(invalid_count LESS 1)
    message(FATAL_ERROR "windows_intent_v2_vectors_have_no_invalid_cases")
endif()
math(EXPR invalid_last "${invalid_count} - 1")
foreach(index RANGE 0 ${invalid_last})
    string(JSON name GET "${vectors}" invalidVectors ${index} name)
    string(JSON json GET "${vectors}" invalidVectors ${index} json)
    run_codec(invalid "${name}" "${json}")
endforeach()

message(STATUS
    "ok: Windows pure C++ codec replayed ${valid_count} valid and ${invalid_count} invalid shared vectors")
