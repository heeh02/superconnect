cmake_minimum_required(VERSION 3.24)

if(NOT DEFINED SUPERCONNECT_WINDOWS_SOURCE_DIR
   OR NOT DEFINED SUPERCONNECT_WINDOWS_FIXTURE_BINARY_DIR)
    message(FATAL_ERROR "windows_product_rust_fixture_missing_paths")
endif()
function(require_tokens source_variable error_prefix)
    foreach(token IN LISTS ARGN)
        string(FIND "${${source_variable}}" "${token}" token_offset)
        if(token_offset EQUAL -1)
            message(FATAL_ERROR "${error_prefix}:${token}")
        endif()
    endforeach()
endfunction()
function(forbid_tokens source_variable error_prefix)
    foreach(token IN LISTS ARGN)
        string(FIND "${${source_variable}}" "${token}" token_offset)
        if(NOT token_offset EQUAL -1)
            message(FATAL_ERROR "${error_prefix}:${token}")
        endif()
    endforeach()
endfunction()
function(find_forbidden_identifier source_variable output_variable)
    string(REGEX MATCHALL "[A-Za-z_][A-Za-z0-9_]*" identifiers "${${source_variable}}")
    set(found "")
    foreach(token IN LISTS ARGN)
        list(FIND identifiers "${token}" token_index)
        if(NOT token_index EQUAL -1)
            set(found "${token}")
            break()
        endif()
    endforeach()
    set(${output_variable} "${found}" PARENT_SCOPE)
endfunction()
function(scan_removed_core_abi_files output_variable)
    set(scan_source "")
    foreach(scan_file IN LISTS ARGN)
        file(READ "${scan_file}" scan_contents)
        string(APPEND scan_source "\n${scan_contents}")
    endforeach()
    find_forbidden_identifier(scan_source scan_match ${removed_core_abi_source_symbols})
    set(${output_variable} "${scan_match}" PARENT_SCOPE)
endfunction()
file(STRINGS "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/tests/removed_core_abi_forbid_tokens.txt"
    removed_core_abi_symbols)
set(expected_removed_core_abi_symbols sc_capture_arm sc_capture_hooks_ready sc_capture_on_key
    sc_capture_on_pointer sc_capture_release_complete sc_capture_request_release
    sc_frame_decoder_free sc_frame_decoder_new sc_frame_decoder_push sc_frame_decoder_reset
    sc_frame_encode sc_input_decode sc_input_encode sc_input_is_replaceable
    sc_rust_core_abi_version)
if(NOT "${removed_core_abi_symbols}" STREQUAL "${expected_removed_core_abi_symbols}")
    message(FATAL_ERROR "windows_removed_core_abi_forbid_token_set_changed")
endif()
set(removed_core_abi_source_symbols ${removed_core_abi_symbols}
    SC_ALLOW_DEPRECATED_API SC_RUST_CORE_ABI_VERSION SC_RUST_OK
    SC_RUST_INVALID_ARGUMENT SC_RUST_FRAME_TOO_LARGE SC_RUST_CALLBACK_ABORTED
    SC_RUST_INTERNAL_ERROR SC_RUST_BUFFER_TOO_SMALL SC_RUST_DECODER_POISONED
    ScFrameCallback superconnect_rust_core
    InputCaptureController InputCaptureState LocalKey InputDecision ScInputDecision
    input_capture_controller
    SC_CAPTURE_LOCAL SC_CAPTURE_ARMED SC_CAPTURE_REMOTE SC_CAPTURE_RELEASING
    SC_LOCAL_KEY_OTHER SC_LOCAL_KEY_LEFT_ALT SC_LOCAL_KEY_RIGHT_ALT SC_LOCAL_KEY_ESCAPE
    CAPTURE_LOCAL CAPTURE_ARMED CAPTURE_REMOTE CAPTURE_RELEASING LOCAL_KEY_RIGHT_ALT
    capture_arm capture_hooks_ready capture_on_key capture_on_pointer
    capture_release_complete capture_request_release
    cng_auth_compatibility_oracle run_cng_auth_known_answer_tests)
set(removed_abi_fixture_dir
    "${SUPERCONNECT_WINDOWS_FIXTURE_BINARY_DIR}/removed-core-abi-source-fixture")
file(REMOVE_RECURSE "${removed_abi_fixture_dir}")
file(MAKE_DIRECTORY "${removed_abi_fixture_dir}")
set(clean_removed_abi_fixture "${removed_abi_fixture_dir}/clean.cpp")
set(contaminated_removed_abi_fixture "${removed_abi_fixture_dir}/contaminated.cpp")
set(clean_removed_abi_source "")
foreach(symbol IN LISTS removed_core_abi_symbols)
    string(APPEND clean_removed_abi_source "${symbol}_v1 my_${symbol} ")
endforeach()
file(WRITE "${clean_removed_abi_fixture}" "${clean_removed_abi_source}\n")
scan_removed_core_abi_files(clean_removed_abi_match "${clean_removed_abi_fixture}")
if(NOT clean_removed_abi_match STREQUAL "")
    message(FATAL_ERROR "windows_removed_core_abi_identifier_clean_failed:${clean_removed_abi_match}")
endif()
foreach(symbol IN LISTS removed_core_abi_symbols)
    file(WRITE "${contaminated_removed_abi_fixture}"
        "${clean_removed_abi_source} ${symbol}\n")
    scan_removed_core_abi_files(contaminated_removed_abi_match
        "${contaminated_removed_abi_fixture}")
    if(NOT contaminated_removed_abi_match STREQUAL "${symbol}")
        message(FATAL_ERROR "windows_removed_core_abi_identifier_insert_one_failed:${symbol}")
    endif()
endforeach()
file(REMOVE_RECURSE "${removed_abi_fixture_dir}")
file(GLOB_RECURSE removed_core_abi_source_files LIST_DIRECTORIES false
    "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/*.c"
    "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/*.cpp"
    "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/*.h"
    "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/*.hpp"
    "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/../core/include/*.h"
    "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/../core/src/*.rs"
    "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/../core/tests/*.c"
    "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/../core/tests/*.rs")
list(APPEND removed_core_abi_source_files
    "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/CMakeLists.txt"
    "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/tests/core_tests.cpp"
    "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/../core/README.md"
    "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/README.md"
    "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/../tools/target_core_abi_probe.c"
    "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/../tools/tests/test_harmony_core_abi_member.py"
    "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/../harmony/entry/src/main/cpp/CoreAbiObserverV1.cpp")
foreach(retired_capture_source IN ITEMS
        "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/input/input_capture_controller.cpp"
        "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/input/input_capture_controller.hpp")
    if(EXISTS "${retired_capture_source}")
        message(FATAL_ERROR "windows_retired_input_capture_source_returned")
    endif()
endforeach()
if(EXISTS "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/tests/cng_auth_compatibility_oracle.cpp")
    message(FATAL_ERROR "windows_cng_auth_compatibility_oracle_returned")
endif()
file(READ "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/CMakeLists.txt" windows_cmake_source)
forbid_tokens(windows_cmake_source windows_rust_core_option_retained
    "option(SUPERCONNECT_ENABLE_RUST_CORE")
foreach(retired_core_abi_file IN ITEMS
        "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/../core/include/superconnect_rust_core.h"
        "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/tests/primitive_capture_forbid_tokens.txt")
    if(EXISTS "${retired_core_abi_file}")
        message(FATAL_ERROR "windows_retired_core_abi_file_returned")
    endif()
endforeach()
scan_removed_core_abi_files(removed_core_abi_match ${removed_core_abi_source_files})
if(NOT removed_core_abi_match STREQUAL "")
    message(FATAL_ERROR "windows_removed_core_abi_source_retained:${removed_core_abi_match}")
endif()
file(READ "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/../core/include/superconnect_core.h"
    canonical_core_header)
find_forbidden_identifier(canonical_core_header removed_core_header_match ScInputEvent)
if(NOT removed_core_header_match STREQUAL "")
    message(FATAL_ERROR "windows_removed_core_abi_header_retained:${removed_core_header_match}")
endif()
file(READ
    "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/win/cng_receiver_authenticator.cpp"
    active_auth_source)
forbid_tokens(active_auth_source windows_active_auth_still_implements_deterministic_crypto
        BCryptCreateHash
        BCryptSecretAgreement
        BCryptDeriveKey
        BCryptEncrypt
        BCryptDecrypt
        BCryptGenerateKeyPair)
file(READ
    "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/win/windows_receiver_server.cpp"
    active_receiver_source)
set(receiver_monolith_source "${active_receiver_source}")
file(READ
    "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/win/windows_receiver_admission.cpp"
    active_admission_source)
file(READ
    "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/win/windows_receiver_listener.cpp"
    windows_listener_source)
string(APPEND active_receiver_source
    "\n${active_admission_source}\n${windows_listener_source}")
require_tokens(active_receiver_source windows_active_receiver_missing_rust_admission
        "sc_windows_admission_active_marker_v1"
        "SC_ADMISSION_EVENT_ACCEPTED"
        "SC_ADMISSION_EVENT_PAIRING_PROMPT"
        "SC_ADMISSION_EVENT_AUTHENTICATED"
        "SC_ADMISSION_EVENT_TIMED_OUT"
        "SC_ADMISSION_EVENT_CLOSED"
        "SC_ADMISSION_EFFECT_PENDING_RELEASED"
        "SC_ADMISSION_EFFECT_ACTIVE_RELEASED")

file(READ
    "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/core/receiver_session.cpp"
    receiver_session_source)
file(READ
    "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/core/receiver_session_effects.cpp"
    receiver_session_effects_source)
file(READ
    "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/core/receiver_session_ingress.cpp"
    receiver_session_ingress_source)
file(READ
    "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/core/receiver_session_output.cpp"
    receiver_session_output_source)
file(READ
    "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/core/receiver_staged_ingress.cpp"
    receiver_staged_ingress_source)
file(READ
    "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/core/rust_session.cpp"
    rust_session_source)
file(READ
    "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/core/rust_secure_connection.cpp"
    rust_secure_connection_source)
file(READ
    "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/core/rust_capability.cpp"
    rust_capability_source)
file(READ
    "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/core/receiver_session_capability.cpp"
    receiver_capability_source)
file(READ
    "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/core/receiver_session_capability_intent_v2.cpp"
    receiver_capability_intent_v2_source)
string(APPEND receiver_session_source
    "\n${receiver_session_output_source}"
    "\n${receiver_session_effects_source}\n${receiver_session_ingress_source}"
    "\n${receiver_staged_ingress_source}\n${rust_session_source}"
    "\n${rust_secure_connection_source}"
    "\n${rust_capability_source}\n${receiver_capability_source}"
    "\n${receiver_capability_intent_v2_source}")
require_tokens(receiver_session_source windows_active_session_missing_rust_seam
        "callbacks_.onPairingPrompt"
        "callbacks_.onAuthenticationReady"
        "sc_windows_session_active_marker_v1"
        "sc_windows_secure_connection_active_marker_v1"
        "sc_secure_connection_new_v1"
        "sc_secure_connection_observe_record_version_v1"
        "sc_secure_connection_apply_session_v1"
        "sc_secure_connection_record_material_prepared_v1"
        "sc_secure_connection_records_activated_v1"
        "sc_secure_connection_seal_frame_v1"
        "sc_secure_connection_push_v1"
        "sc_secure_connection_next_inbound_v1"
        "sc_secure_connection_consume_inbound_v1"
        "sessionCore_->observe_record_version"
        "sessionCore_->seal_frame"
        "RustSecureConnection::push_stage"
        "runtime.push_stage"
        "run_receiver_staged_ingress"
        "ReceiverStagedRouteResult::staleGeneration"
        "frame.zeroize()"
        "runtime.close()"
        "callbacks_.sendFinalAckAndWait"
        "SC_SESSION_EVENT_PEER_HELLO"
        "SC_SESSION_EFFECT_CLAIM_ADMISSION"
        "SC_SESSION_EFFECT_SUBMIT_FINAL_HELLO_ACK"
        "SC_SESSION_EFFECT_SUBMIT_FINAL_AUTH_ACK"
        "SC_SESSION_EFFECT_NOTIFY_READY"
        "SC_SESSION_EFFECT_RELEASE_ADMISSION"
        "sc_windows_capability_active_marker_v1"
        "SC_CAPABILITY_EVENT_PEER_HELLO"
        "SC_CAPABILITY_EVENT_OFFER"
        "sc_capability_wire_decode_v1"
        "sc_capability_wire_encode_v1"
        "SC_CAPABILITY_EFFECT_CONNECTED"
        "SC_CAPABILITY_EFFECT_FATAL"
        "sc_windows_capability_intent_v2_active_marker_v2"
        "sc_capability_intent_negotiation_new_v2"
        "sc_capability_intent_negotiation_apply_v2"
        "sc_capability_intent_negotiation_snapshot_v2"
        "sc_capability_intent_negotiation_free_v2"
        "SC_CAPABILITY_INTENT_EVENT_PEER_HELLO"
        "SC_CAPABILITY_INTENT_EVENT_OFFER"
        "SC_CAPABILITY_INTENT_EVENT_COMMIT"
        "SC_CAPABILITY_INTENT_EFFECT_SEND_SELECTION"
        "SC_CAPABILITY_INTENT_EFFECT_CONNECTED"
        "SC_CAPABILITY_INTENT_EFFECT_FATAL"
        "decode_capability_intent_profile_v2"
        "encode_capability_intent_profile_v2"
        "decode_capability_intent_v2_wire"
        "encode_capability_intent_v2_wire"
        "callbacks_.onCapabilityBinding")
forbid_tokens(receiver_session_source windows_secure_session_shadow_retained
        "decoder_.push" "control_envelope(payload)")

file(READ "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/product/windows_product_composition.hpp"
    product_composition_header)
file(READ "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/product/standard_composition.cpp"
    standard_composition_source)
file(READ "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/win/receiver_main.cpp" receiver_main_source)
file(READ "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/win/windows_receiver_runtime.cpp"
    receiver_runtime_source)
require_tokens(receiver_main_source windows_active_receiver_presentation_missing
    "gInputHost->state()")
string(CONCAT capability_profile_product_source
    "${product_composition_header}\n${standard_composition_source}"
    "\n${receiver_main_source}\n${receiver_runtime_source}\n${active_receiver_source}")
require_tokens(capability_profile_product_source windows_product_missing_intent_v2_profile
        "capabilityIntentProductProfile"
        "SC_COLLABORATION_INTENT_BIT_ROLE_SINK"
        "SC_COLLABORATION_INTENT_BIT_SOURCE_EXTEND"
        "SC_COLLABORATION_INTENT_BIT_SOURCE_MIRROR"
        "SC_COLLABORATION_INTENT_BIT_SOURCE_PRIMARY"
        "composition.capabilityIntentProductProfile"
        "capabilityIntentProductProfile_")

file(READ "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/core/rust_input_ownership.cpp"
    rust_input_ownership_source)
file(READ "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/input/input_ownership_driver.cpp"
    input_ownership_driver_source)
file(READ "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/win/windows_input_capture.cpp"
    windows_input_capture_source)
file(READ "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/win/windows_input_ownership_host.cpp"
    windows_input_host_source)
file(READ "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/win/windows_input_ownership_host.hpp"
    windows_input_host_header)
file(READ
    "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/win/receiver_main.cpp"
    receiver_main_source)
string(APPEND input_ownership_driver_source
    "\n${rust_input_ownership_source}\n${windows_input_capture_source}"
    "\n${windows_input_host_source}\n${windows_input_host_header}"
    "\n${receiver_main_source}\n${receiver_runtime_source}\n${active_receiver_source}")

file(READ
    "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/core/rust_receiver_progress.cpp"
    rust_receiver_progress_source)
file(READ
    "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/media/receiver_progress_driver.cpp"
    receiver_progress_driver_source)
file(READ
    "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/media/receiver_progress_feedback.cpp"
    receiver_progress_feedback_source)
file(READ
    "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/media/receiver_progress_feedback.hpp"
    receiver_progress_feedback_header)
file(READ
    "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/core/received_video_access_unit.cpp"
    received_video_source)
find_program(SUPERCONNECT_CODEC_SCANNER_PYTHON NAMES python3 python REQUIRED)
execute_process(COMMAND "${SUPERCONNECT_CODEC_SCANNER_PYTHON}"
        "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/tests/frame_codec_source_contract.py"
        "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/core/frame_codec.cpp"
        "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/core/frame_codec.hpp"
        "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/core/input_codec.cpp"
        "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/core/input_codec.hpp"
        "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/core/received_video_access_unit.cpp"
        "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/core/received_video_access_unit.hpp"
        "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/CMakeLists.txt"
        "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src"
    RESULT_VARIABLE codec_contract_status ERROR_VARIABLE codec_contract_error)
if(NOT codec_contract_status EQUAL 0)
    message(FATAL_ERROR "${codec_contract_error}")
endif()
file(READ
    "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/win/windows_video_pipeline.cpp"
    windows_video_pipeline_source)
file(READ
    "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/win/mf_video_decoder.cpp"
    mf_decoder_source)
file(READ
    "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/win/d3d11_video_renderer.cpp"
    d3d_renderer_source)
string(CONCAT receiver_progress_active_source
    "${rust_receiver_progress_source}\n${receiver_progress_driver_source}"
    "\n${receiver_progress_feedback_source}\n${receiver_progress_feedback_header}"
    "\n${received_video_source}\n${receiver_session_source}"
    "\n${windows_video_pipeline_source}\n${mf_decoder_source}\n${d3d_renderer_source}"
    "\n${receiver_main_source}\n${active_receiver_source}")
require_tokens(receiver_progress_active_source windows_active_receiver_progress_missing
        "sc_windows_receiver_progress_active_marker_v1"
        "sc_receiver_progress_new_v1"
        "sc_receiver_progress_apply_v1"
        "sc_receiver_progress_snapshot_v1"
        "sc_receiver_progress_free_v1"
        "sc_receiver_progress_wire_encode_v1"
        "sc_input_reset_wire_encode_v1"
        "sc_keyframe_request_wire_encode_v1"
        "sc_video_config_wire_decode_v1"
        "sc_session_control_wire_encode_v1" "sc_session_control_wire_decode_v1"
        "sc_session_hello_wire_encode_v1" "sc_session_hello_wire_decode_v1"
        "sc_capability_wire_encode_v1" "sc_capability_wire_decode_v1"
        "ScInputResetWireV1"
        "SC_INPUT_RESET_REASON_MAX_BYTES_V1"
        "ScKeyframeRequestWireV1"
        "ScVideoConfigWireV1"
        "SC_KEYFRAME_REQUEST_REASON_UNSPECIFIED"
        "ScSessionControlWireV1" "SC_SESSION_CONTROL_KIND_PING_V1"
        "ScSessionHelloWireV1" "SC_SESSION_HELLO_KIND_HELLO_V1"
        "ScReceiverProgressWireV1"
        "SC_BUFFER_TOO_SMALL"
        "written != output.size()"
        "SC_RECEIVER_PROGRESS_EVENT_OBSERVATION_ENDED"
        "sc_video_meta_decode_v1"
        "progress_.receiver_complete"
        "progress_.decoder_submit"
        "progress_.decoder_output"
        "progress_.render_called"
        "progress_.observation_ended"
        "ReceiverProgressFeedbackPublisher"
        "callbacks_.sendReceiverProgress"
        "publish_receiver_progress"
        "OutboundClass::receiverProgress"
        "receiver_progress"
        "kMaxExactJsonInteger"
        "snapshot.stage_counts"
        "snapshot.latest_source_frame_ids"
        "ReceiverPresentationFact::mediaProgress"
        "DecoderFrameFact"
        "streamEpoch"
        "pendingFrames_"
        "GetSampleTime"
        "renderSubmitted")
forbid_tokens(receiver_progress_feedback_source windows_receiver_progress_feedback_expands_hot_path
        "std::jthread"
        "CreateWindow"
        "PostMessage"
        "SC_RECEIVER_PROGRESS_EVENT_PRESENTED")
forbid_tokens(receiver_progress_active_source windows_receiver_progress_fakes_presentation
        "progress_.presented"
        "onPresented_"
        "mediaAnchorPresented")

require_tokens(input_ownership_driver_source windows_active_input_ownership_missing
        "sc_windows_input_ownership_active_marker_v1"
        "SC_INPUT_OWNERSHIP_EVENT_BEGIN"
        "SC_INPUT_OWNERSHIP_EVENT_DRIVER_READY"
        "SC_INPUT_OWNERSHIP_EVENT_DRIVER_FAILED"
        "SC_INPUT_OWNERSHIP_EVENT_ESCAPE_GESTURE"
        "SC_INPUT_OWNERSHIP_EVENT_RELEASE_REQUESTED"
        "SC_INPUT_OWNERSHIP_EVENT_CONNECTION_LOST"
        "SC_INPUT_OWNERSHIP_EVENT_DRIVER_RELEASED"
        "SC_INPUT_OWNERSHIP_EVENT_RESET_SEND_SETTLED"
        "SC_INPUT_OWNERSHIP_EFFECT_INSTALL_DRIVER"
        "SC_INPUT_OWNERSHIP_EFFECT_FORWARD_INPUT"
        "SC_INPUT_OWNERSHIP_EFFECT_SEND_REMOTE_RESET"
        "SC_INPUT_OWNERSHIP_EFFECT_RELEASE_DRIVER"
        "SC_INPUT_OWNERSHIP_EFFECT_OWNERSHIP_CHANGED"
        "SC_INPUT_OWNERSHIP_EFFECT_FATAL"
        "inputHost->available()"
        "ready_generation"
        "callbacks_.onDisconnected"
        "ownership_->connection_lost"
        "LLKHF_INJECTED"
        "LLMHF_INJECTED"
        "VK_RMENU"
        "down && !active_->rightAltHeld_"
        "!down && active_->rightAltHeld_"
        "ownership_.escape(\"right_alt\")"
        "right_alt_held()"
        "context.inputHost->available()"
        "ownership_.route_input")

file(READ
    "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/core/rust_listener_lifecycle.cpp"
    rust_listener_source)
file(READ
    "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/listener/listener_lifecycle_driver.cpp"
    listener_driver_source)
string(APPEND listener_driver_source
    "\n${rust_listener_source}\n${windows_listener_source}")
require_tokens(listener_driver_source windows_active_listener_missing
        "sc_windows_listener_lifecycle_active_marker_v1"
        "SC_LISTENER_EVENT_APP_STARTED"
        "SC_LISTENER_EVENT_APP_STOPPED"
        "SC_LISTENER_EVENT_BIND_SUCCEEDED"
        "SC_LISTENER_EVENT_BIND_FAILED"
        "SC_LISTENER_EVENT_TIMER_FIRED"
        "SC_LISTENER_EFFECT_START_LISTENER"
        "SC_LISTENER_EFFECT_STOP_LISTENER"
        "SC_LISTENER_EFFECT_ARM_TIMER"
        "SC_LISTENER_EFFECT_CANCEL_TIMER"
        "listenerLifecycle_->start()"
        "listenerLifecycle_->stop()"
        "listenerLifecycle_->bind_succeeded"
        "listenerLifecycle_->bind_failed"
        "listenerLifecycle_->timer_fired")
forbid_tokens(receiver_monolith_source windows_receiver_server_retains_listener_policy
        "bool WindowsReceiverServer::start"
        "void WindowsReceiverServer::stop"
        "bind(listener"
        "listen(listener")
string(CONCAT primitive_input_source
    "${windows_input_capture_source}\n${windows_input_host_source}\n${receiver_main_source}")
forbid_tokens(primitive_input_source windows_product_uses_primitive_input_fsm
        "gController"
        "InputCaptureController"
        "send_input_reset(\"right_alt\")")
string(FIND
    "${active_receiver_source}\n${receiver_session_source}"
    "send_input_reset(\"disconnect\")"
    duplicate_disconnect_reset)
if(NOT duplicate_disconnect_reset EQUAL -1)
    message(FATAL_ERROR "windows_receiver_bypasses_input_ownership_disconnect_reset")
endif()

file(READ "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/CMakeLists.txt" windows_cmake_source)
foreach(retired_codec IN ITEMS
        frame_codec_compatibility.cpp
        input_codec_compatibility.cpp
        received_video_access_unit_compatibility.cpp)
    if(EXISTS "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/tests/compatibility/${retired_codec}")
        message(FATAL_ERROR "windows_rust_off_codec_oracle_returned:${retired_codec}")
    endif()
endforeach()
forbid_tokens(windows_cmake_source windows_retired_input_capture_source_returned
    "input_capture_controller.cpp")
require_tokens(windows_cmake_source windows_input_ownership_composition_missing
        "src/core/rust_input_ownership.cpp"
        "src/core/rust_listener_lifecycle.cpp"
        "src/core/rust_receiver_presentation.cpp"
        "src/core/rust_receiver_progress.cpp"
        "src/input/input_ownership_driver.cpp"
        "src/listener/listener_lifecycle_driver.cpp"
        "src/media/receiver_progress_driver.cpp"
        "src/media/receiver_progress_feedback.cpp"
        "src/win/windows_input_ownership_host.cpp"
        "src/win/windows_receiver_listener.cpp"
        "SUPERCONNECT_HAS_RUST_INPUT_OWNERSHIP=1"
        "SUPERCONNECT_HAS_RUST_LISTENER_LIFECYCLE=1"
        "SUPERCONNECT_HAS_RUST_RECEIVER_PRESENTATION=1"
        "SUPERCONNECT_HAS_RUST_RECEIVER_PROGRESS=1"
        "superconnect_windows_rust_input_ownership_active_tests"
        "superconnect_windows_rust_listener_lifecycle_active_tests"
        "superconnect_windows_rust_receiver_presentation_active_tests"
        "superconnect_windows_receiver_progress_active_tests")
include("${SUPERCONNECT_WINDOWS_SOURCE_DIR}/tests/presentation_product_fixture.cmake")

file(READ
    "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/win/receiver_main.cpp"
    product_composition_source)
string(APPEND product_composition_source "\n${receiver_runtime_source}")
require_tokens(product_composition_source windows_product_missing_capability_authorization
        "windows_product_composition"
        "composition.authorizedCapabilities")
forbid_tokens(product_composition_source windows_product_gui_owns_edition_policy
    "edition_authorized_capabilities" "SC_CAPABILITY_BIT_")
require_tokens(active_auth_source windows_active_auth_missing_rust_route
        "RustAuthV1::runtime_available"
        "RustAuthV1::validate_peer_id"
        "RustAuthV1::public_key"
        "RustAuthV1::derive_pair_key"
        "RustAuthV1::seal_pair_secret"
        "RustAuthV1::verify_proof"
        "RustAuthV1::create_proof")

function(assert_rust_off_rejected product diagnostic suffix)
    set(binary_dir "${SUPERCONNECT_WINDOWS_FIXTURE_BINARY_DIR}-${suffix}")
    file(REMOVE_RECURSE "${binary_dir}")
    execute_process(COMMAND "${CMAKE_COMMAND}"
            -S "${SUPERCONNECT_WINDOWS_SOURCE_DIR}" -B "${binary_dir}"
            -DSUPERCONNECT_BUILD_WINDOWS_PRODUCT=${product}
            -DSUPERCONNECT_ENABLE_RUST_CORE=OFF
        RESULT_VARIABLE status OUTPUT_VARIABLE stdout ERROR_VARIABLE stderr)
    if(status EQUAL 0)
        message(FATAL_ERROR "windows_${suffix}_without_rust_unexpectedly_configured")
    endif()
    set(output "${stdout}\n${stderr}")
    if(NOT output MATCHES "${diagnostic}")
        message(FATAL_ERROR "windows_${suffix}_without_rust_failed_for_wrong_reason:\n${output}")
    endif()
endfunction()
assert_rust_off_rejected(ON windows_product_requires_rust_core product)
assert_rust_off_rejected(OFF windows_rust_core_required nonproduct)

message(STATUS "ok: Windows GUI product uses Rust auth/admission/session/capability/input/listener/receiver-progress/presentation authority and fails closed without core")
