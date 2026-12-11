cmake_minimum_required(VERSION 3.24)

if(NOT DEFINED SUPERCONNECT_WINDOWS_SOURCE_DIR)
    message(FATAL_ERROR "windows_presentation_fixture_missing_source")
endif()

function(find_retired_presentation_identifier source_variable output_variable)
    string(REGEX MATCHALL "[A-Za-z_][A-Za-z0-9_]*" identifiers "${${source_variable}}")
    set(found "")
    foreach(identifier IN ITEMS
            ReceiverPresentationCompatibilityOracle
            SUPERCONNECT_WINDOWS_TEST_ONLY_RECEIVER_PRESENTATION_COMPATIBILITY
            superconnect_windows_receiver_presentation_compatibility_oracle)
        list(FIND identifiers "${identifier}" identifier_index)
        if(NOT identifier_index EQUAL -1)
            set(found "${identifier}")
        endif()
    endforeach()
    set(${output_variable} "${found}" PARENT_SCOPE)
endfunction()

set(clean_retired_presentation_fixture
    "RustReceiverPresentation ReceiverPresentationCompatibilityOracleV2 my_superconnect_windows_receiver_presentation_compatibility_oracle")
find_retired_presentation_identifier(clean_retired_presentation_fixture clean_retired_identifier)
if(NOT clean_retired_identifier STREQUAL "")
    message(FATAL_ERROR "windows_retired_presentation_identifier_clean_fixture_failed")
endif()
foreach(identifier IN ITEMS
        ReceiverPresentationCompatibilityOracle
        SUPERCONNECT_WINDOWS_TEST_ONLY_RECEIVER_PRESENTATION_COMPATIBILITY
        superconnect_windows_receiver_presentation_compatibility_oracle)
    set(contaminated_retired_presentation_fixture "${clean_retired_presentation_fixture} ${identifier}")
    find_retired_presentation_identifier(contaminated_retired_presentation_fixture contaminated_retired_identifier)
    if(NOT contaminated_retired_identifier STREQUAL "${identifier}")
        message(FATAL_ERROR
            "windows_retired_presentation_identifier_insert_one_failed:${identifier}")
    endif()
endforeach()

set(main "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/win/receiver_main.cpp")
set(product_bootstrap "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/win/windows_product_main.cpp")
set(runtime "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/win/windows_receiver_runtime.cpp")
set(runtime_header "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/win/windows_receiver_runtime.hpp")
set(model "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/presentation/receiver_presentation.hpp")
set(model_impl "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/presentation/receiver_presentation.cpp")
set(rust_model "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/core/rust_receiver_presentation.hpp")
set(rust_model_impl "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/core/rust_receiver_presentation.cpp")
set(layout "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/presentation/receiver_layout.cpp")
set(layout_header "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/presentation/receiver_layout.hpp")
set(view "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/win/windows_receiver_view.cpp")
set(view_header "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/win/windows_receiver_view.hpp")
set(home "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/win/windows_device_home.cpp")
set(home_header "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/win/windows_device_home.hpp")
set(source_view "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/win/windows_source_view.cpp")
set(source_view_header "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/win/windows_source_view.hpp")
set(mirror "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/win/windows_mirror_window.cpp")
set(mirror_header "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/win/windows_mirror_window.hpp")
set(phone_control "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/win/windows_phone_control.cpp")
set(phone_control_header "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/win/windows_phone_control.hpp")
set(phone_control_binding
    "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/win/windows_phone_control_binding.hpp")
set(window_controller
    "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/win/windows_window_controller.cpp")
set(window_controller_header
    "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/win/windows_window_controller.hpp")
set(gui_projection "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/win/windows_gui_projection.cpp")
set(gui_projection_header "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/win/windows_gui_projection.hpp")
set(theme "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/win/windows_theme_tokens.generated.hpp")
set(server "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/win/windows_receiver_server.cpp")
set(server_header "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/win/windows_receiver_server.hpp")
set(listener "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/win/windows_receiver_listener.cpp")
set(admission "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/win/windows_receiver_admission.cpp")
set(video_pipeline "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/win/windows_video_pipeline.cpp")
set(video_pipeline_header
    "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/win/windows_video_pipeline.hpp")
set(video_buffer_wipe
    "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/win/windows_video_buffer_wipe.hpp")
set(video_decoder "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/win/mf_video_decoder.cpp")
set(video_decoder_header "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/win/mf_video_decoder.hpp")
set(progress_driver "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/media/receiver_progress_driver.cpp")
set(progress_driver_header
    "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/media/receiver_progress_driver.hpp")
set(cmake_source "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/CMakeLists.txt")

# Keep the seal on the reviewed presentation product graph. Unrelated Windows codecs, release
# fixtures and tests retain their own executable gates and the frozen-candidate inventory; they do
# not force a presentation reseal merely because their source bytes change.
set(presentation_authority_files
    "${cmake_source}"
    "${main}" "${product_bootstrap}" "${runtime}" "${runtime_header}"
    "${model}" "${model_impl}" "${rust_model}" "${rust_model_impl}"
    "${layout}" "${layout_header}" "${view}" "${view_header}"
    "${home}" "${home_header}" "${source_view}" "${source_view_header}"
    "${mirror}" "${mirror_header}" "${phone_control}" "${phone_control_header}"
    "${phone_control_binding}" "${window_controller}" "${window_controller_header}"
    "${gui_projection}" "${gui_projection_header}" "${theme}"
    "${server}" "${server_header}" "${listener}" "${admission}"
    "${video_pipeline}" "${video_pipeline_header}" "${video_buffer_wipe}"
    "${video_decoder}" "${video_decoder_header}"
    "${progress_driver}" "${progress_driver_header}"
    "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/tests/rust_receiver_presentation_active_tests.cpp"
    "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/tests/windows_device_home_tests.cpp"
    "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/tests/windows_gui_projection_tests.cpp"
    "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/tests/windows_mirror_geometry_tests.cpp"
    "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/tests/windows_phone_control_tests.cpp"
    "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/tests/windows_product_mirror_pipeline_tests.cpp"
    "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/tests/windows_receiver_stop_tests.cpp"
)

foreach(required_file IN LISTS presentation_authority_files)
    if(NOT EXISTS "${required_file}")
        message(FATAL_ERROR "windows_typed_presentation_missing_file:${required_file}")
    endif()
endforeach()

list(SORT presentation_authority_files)
set(presentation_authority_payload "")
string(ASCII 13 presentation_carriage_return)
foreach(authority_file IN LISTS presentation_authority_files)
    file(RELATIVE_PATH authority_path "${SUPERCONNECT_WINDOWS_SOURCE_DIR}" "${authority_file}")
    # Hash semantic text bytes, not checkout-specific CRLF/LF materialization. PowerShell sources
    # are CRLF in a normal worktree but LF in git-archive and some CI checkouts.
    file(READ "${authority_file}" authority_contents)
    string(REPLACE "${presentation_carriage_return}" "" authority_contents "${authority_contents}")
    string(SHA256 authority_hash "${authority_contents}")
    if(SUPERCONNECT_PRINT_PRESENTATION_AUTHORITY_SEAL_DETAILS)
        message(STATUS "windows_presentation_authority_member:${authority_path}:${authority_hash}")
    endif()
    string(APPEND presentation_authority_payload "${authority_path}:${authority_hash}\n")
endforeach()
string(SHA256 presentation_authority_seal "${presentation_authority_payload}")

file(READ "${video_decoder}" receiver_decoder_source)
foreach(required IN ITEMS
        "decoder_->GetAttributes(&transformAttributes)"
        "transformAttributes->SetUINT32(MF_LOW_LATENCY, TRUE)")
    string(FIND "${receiver_decoder_source}" "${required}" required_index)
    if(required_index EQUAL -1)
        message(FATAL_ERROR "windows_receiver_mf_low_latency_missing:${required}")
    endif()
endforeach()
foreach(forbidden IN ITEMS "CODECAPI_AVLowLatencyMode" "lowLatency.vt = VT_BOOL")
    string(FIND "${receiver_decoder_source}" "${forbidden}" forbidden_index)
    if(NOT forbidden_index EQUAL -1)
        message(FATAL_ERROR "windows_receiver_mf_low_latency_variant_retained:${forbidden}")
    endif()
endforeach()

file(READ
    "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/win/windows_video_pipeline.cpp"
    receiver_recovery_pipeline_source
)
file(READ "${video_pipeline_header}" receiver_recovery_pipeline_header_source)
file(READ "${video_buffer_wipe}" receiver_video_buffer_wipe_source)
file(READ "${cmake_source}" cmake_contents)
string(CONCAT receiver_video_wipe_authority
    "${receiver_recovery_pipeline_source}\n"
    "${receiver_recovery_pipeline_header_source}\n"
    "${receiver_video_buffer_wipe_source}")
foreach(required IN ITEMS
        "WindowsVideoScopedByteWipe inputFrameWipe(&frame)"
        "WindowsVideoScopedByteWipe poppedFrameWipe(frame ? &frame->bytes : nullptr)"
        "for (auto& frame : frames_) windows_video_wipe_bytes(frame.bytes)"
        "SecureZeroMemory(bytes.data(), bytes.size())")
    string(FIND "${receiver_video_wipe_authority}" "${required}" required_index)
    if(required_index EQUAL -1)
        message(FATAL_ERROR "windows_receiver_video_wipe_missing:${required}")
    endif()
endforeach()
foreach(required IN ITEMS
        "superconnect_windows_video_buffer_wipe_tests"
        "tests/windows_video_buffer_wipe_tests.cpp")
    string(FIND "${cmake_contents}" "${required}" required_index)
    if(required_index EQUAL -1)
        message(FATAL_ERROR "windows_receiver_video_wipe_test_missing:${required}")
    endif()
endforeach()
string(FIND "${receiver_recovery_pipeline_source}"
    "if (waitingForKeyframe_ && recoveryTracker_.awaiting_anchor()) {"
    receiver_recovery_gate_index
)
string(FIND "${receiver_recovery_pipeline_source}"
    "if (keyframe) {\n            waitingForKeyframe_ = false;\n            frames_.push_back({"
    receiver_recovery_idr_queue_index
)
string(FIND "${receiver_recovery_pipeline_source}"
    "} else if (!waitingForKeyframe_) {\n            frames_.push_back({"
    receiver_recovery_p_queue_index
)
if(receiver_recovery_gate_index EQUAL -1
   OR receiver_recovery_idr_queue_index EQUAL -1
   OR receiver_recovery_p_queue_index EQUAL -1)
    message(FATAL_ERROR
        "receiver recovery must gate only the matching anchor while awaiting a keyframe"
    )
endif()
if(NOT receiver_recovery_idr_queue_index LESS receiver_recovery_p_queue_index)
    message(FATAL_ERROR
        "queued recovery IDR must leave the following ordered TCP P frame admissible"
    )
endif()
# Reproduce after semantic review with:
# cmake -DSUPERCONNECT_WINDOWS_SOURCE_DIR="$PWD/windows" \
#   -DSUPERCONNECT_PRINT_PRESENTATION_AUTHORITY_SEAL=ON \
#   -P windows/tests/presentation_product_fixture.cmake
if(SUPERCONNECT_PRINT_PRESENTATION_AUTHORITY_SEAL)
    message(STATUS "windows_presentation_authority_seal:${presentation_authority_seal}")
    return()
endif()
# Regenerated with the command above after the reviewed Standard Source slice added the separate
# product bootstrap, canonical initiator/session/recovery owners, WGC/MF/transport runtime, and
# all-device-gated native controls while preserving the existing Receiver presentation path.
# The follow-up adds the cohesive pre-encode media owner and delayed-writer / paced-MFT regressions;
# real media completion releases the latest raw frame instead of dropping an encoded dependency.
# The opt-in Windows/Android lab adds only test sources and CTest registration. Its closing guard
# follows verified UserCancelled semantics; the Standard product/runtime sources are unchanged.
# Real-WGC mode leaves the production capture effect intact and adds a test-owned marker window
# plus an opt-in interactive launcher. Only test sources and CMake registration changed.
# D2-B extracts the existing enrollment prompt into the presentation copy owner, replaces the
# hard-coded Mac/control claim with actual-peer neutral pairing copy, and adds its focused copy
# regression. Approval, permission, protocol and presentation state semantics remain unchanged.
# The Windows ordinary-casting P1 closure selects the transform-level MF_LOW_LATENCY contract and
# proves that the existing single-frame decoder path has a real accepting output consumer.
# D4-R1 adds the explicitly selected Windows Direct Runtime SDK worker, trusted browser effect,
# native device proof and locally verified grant gate while preserving legacy/Store composition.
# Its Windows follow-up makes the existing runtime manage-account command reachable from the
# account control without changing the legacy confirmed account-deletion path or deletion fence.
# The SDK 1.1 successor uses a separate management client and serializes its exact account-deleted
# completion against access-grant acceptance while ordinary revocation keeps deletion semantics.
# D4 interop P1: product TCP loopback is not a trusted-local channel. The existing
# enrollment handshake regression covers loopback while explicit trusted fixtures remain intact.
# External captured-AU replay is test-only; it calls the unchanged production decoder,
# preserves captured identities and does not use EOS to manufacture live output.
# Actual Android AU RED demonstrates coded-height stream change. Preserve MFT output
# format and copy visible NV12 using coded UV offset/stride; timestamps remain unchanged.
# The default encoder regression now uses non-macroblock-aligned visible height 50.
# D4 F11: accepted media progress reprojects actual native input ownership after
# Rust's anchor reset; the native fullscreen ownership gate itself remains unchanged.
# D5: show the remote-control escape hint only for actual remote ownership, and
# retain visible Runtime Restore while Receiver is authorized but Source is not.
# D5: fullscreen restore assertions now follow the fixture's explicit Source
# authorization; locked assertions still run first and product gates are unchanged.
# Four-platform phone mirror: reviewed work-area/aspect sizing, opt-in diagnostics and
# shared renderer/input content geometry. Regenerated from a clean Git worktree;
# copied macOS AppleDouble metadata is not part of the reviewed source snapshot.
# The missing-native-library mutation now targets the Rust Core link block rather
# than the earlier commercial SDK block; production linkage is unchanged.
# Reviewed interactive control adds exact peer-policy consumption, native content input,
# per-capture ownership leases and actual reset writer completion; mirror fallback is closed.
# Nested auth-source seals were regenerated by their explicit print mode after that review.
# The G1 owner narrowed the raw seal to the reviewed presentation authority set above. Its
# executable assertions still bind the task home, mirror, Stop, fullscreen and exact control
# policy consumers; unrelated Windows test additions remain governed by their own test/inventory.
# G1 changing-pixel RED showed the four-frame steady queue could recycle recovery before the
# decoder's first output. Canonical print on 5070 binds the reviewed bounded priming state while
# the executable captured-AU burst regression owns its behavior.
# Review follow-up binds explicit SecureZeroMemory ownership for input, queued and popped AUs.
# The resumed Windows slice adds an operator-owned actual Android H.264 replay through the real
# Standard mirror HWND, product presentation owner and WindowsVideoPipeline. The sample remains
# external evidence; this seal binds the executable consumer and its exact CMake target only.
# The private G1 Mac-peer target reuses these same native presentation owners while selecting its
# own admission and credential namespaces; the separate composition fixture binds that isolation.
# The shared TCP receiver still reports typed session and admission events.
# Include the runtime that forwards progress to Rust and separates the mirror
# render target from the main window that owns pairing confirmation.
# Only the test build changed. Native fixtures share Standard composition and
# the receiver session test can resolve the Win32 transport handle declarations.
set(expected_presentation_authority_seal "2fc0df1de1f26794520bd409fc16c117414497e96555d26b5aefa3773cb54dbd")
if(NOT presentation_authority_seal STREQUAL expected_presentation_authority_seal)
    message(FATAL_ERROR "windows_presentation_authority_seal:${presentation_authority_seal}")
endif()
string(SHA256 presentation_added_file_seal "${presentation_authority_payload}tests/renamed_presentation_reducer.cpp:00\n")
if(presentation_added_file_seal STREQUAL expected_presentation_authority_seal)
    message(FATAL_ERROR "windows_presentation_authority_add_file_fixture_failed")
endif()
file(READ "${cmake_source}" cmake_contents)
string(REGEX MATCHALL "(^|[^A-Za-z0-9_])superconnect_windows_rust_receiver_presentation_active_tests([^A-Za-z0-9_]|$)" active_target_references "${cmake_contents}")
list(LENGTH active_target_references active_target_reference_count)
if(NOT active_target_reference_count EQUAL 7)
    message(FATAL_ERROR "windows_receiver_presentation_target_closure_changed")
endif()
set(active_target_spoof "${cmake_contents}\ntarget_link_libraries(superconnect_windows_rust_receiver_presentation_active_tests PRIVATE RenamedPresentationReducer)\n")
string(REGEX MATCHALL "(^|[^A-Za-z0-9_])superconnect_windows_rust_receiver_presentation_active_tests([^A-Za-z0-9_]|$)" spoof_target_references "${active_target_spoof}")
list(LENGTH spoof_target_references spoof_target_reference_count)
if(NOT spoof_target_reference_count EQUAL 8)
    message(FATAL_ERROR "windows_receiver_presentation_target_spoof_fixture_failed")
endif()
foreach(required IN ITEMS
        "src/win/windows_receiver_runtime.cpp"
        "src/core/rust_receiver_presentation.cpp"
        "SUPERCONNECT_HAS_RUST_RECEIVER_PRESENTATION=1"
        "superconnect_windows_rust_receiver_presentation_active_tests")
    string(FIND "${cmake_contents}" "${required}" offset)
    if(offset EQUAL -1)
        message(FATAL_ERROR "windows_receiver_presentation_graph_missing:${required}")
    endif()
endforeach()

file(READ "${rust_model}" rust_model_source)
file(READ "${rust_model_impl}" rust_model_impl_source)
string(APPEND rust_model_source "\n${rust_model_impl_source}")
foreach(required IN ITEMS
        "ScReceiverPresentationV1"
        "sc_receiver_presentation_new_v1"
        "sc_receiver_presentation_apply_v1"
        "sc_receiver_presentation_snapshot_v1"
        "sc_receiver_presentation_free_v1"
        "sc_windows_receiver_presentation_active_marker_v1")
    string(FIND "${rust_model_source}" "${required}" offset)
    if(offset EQUAL -1)
        message(FATAL_ERROR "windows_rust_receiver_presentation_missing:${required}")
    endif()
endforeach()

file(READ "${model}" model_source)
file(READ "${model_impl}" model_impl_source)
file(READ
    "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/tests/rust_receiver_presentation_active_tests.cpp"
    active_presentation_test_source)
string(CONCAT presentation_owner_sources
    "${cmake_contents}\n${model_source}\n${model_impl_source}\n${active_presentation_test_source}")
find_retired_presentation_identifier(presentation_owner_sources retired_presentation_identifier)
if(NOT retired_presentation_identifier STREQUAL "")
    message(FATAL_ERROR
        "windows_retired_presentation_oracle_retained:${retired_presentation_identifier}")
endif()
if(EXISTS "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/tests/receiver_presentation_tests.cpp")
    message(FATAL_ERROR "windows_retired_presentation_oracle_test_returned")
endif()
foreach(required IN ITEMS
        "listening"
        "authenticating"
        "awaitingApproval"
        "preparingMedia"
        "awaitingAnchor"
        "streaming"
        "recovering"
        "degraded"
        "failed"
        "ReceiverInputState"
        "ReceiverPresentationProgressPhase"
        "ReceiverPresentationBottleneck"
        "anchorDecoded"
        "right_alt_hint_visible")
    string(FIND "${model_source}" "${required}" offset)
    if(offset EQUAL -1)
        message(FATAL_ERROR "windows_typed_presentation_missing:${required}")
    endif()
endforeach()
file(READ "${main}" main_source)
string(FIND "${main_source}" "RustReceiverPresentation" rust_owner_offset)
if(rust_owner_offset EQUAL -1)
    message(FATAL_ERROR "windows_product_receiver_presentation_not_rust_owned")
endif()
string(FIND "${main_source}" "ReceiverPresentationModel" native_owner_offset)
if(NOT native_owner_offset EQUAL -1)
    message(FATAL_ERROR "windows_product_receiver_presentation_still_native_owned")
endif()
foreach(required IN ITEMS
        "ReceiverPresentationEvent"
        "gPresentation->apply(event)"
        "gMirror.create(receiver_runtime_context, [] {\n            if (gServer) gServer->stop_current_peer();\n        })"
        "gMirror.window_owner(),\n        gWindow,\n        gInspectorMailbox,"
        "start_windows_receiver_if_authorized(gMirror.hwnd(), runtime)"
        "gServer->stop_current_peer()"
        "if (gMirror.active() || (gSourceController && gSourceController->source_active()))"
        "const int answer=MessageBoxW(window,"
        "MB_YESNO|MB_ICONQUESTION|MB_DEFBUTTON2);\n            gClosePromptOpen = false;\n            if(answer!=IDYES) return 0;"
        "release_remote_input(\"application_exit\")"
        "WM_GETMINMAXINFO"
        "WM_DPICHANGED"
        "WM_CLOSE"
        "windows_product_composition")
    string(FIND "${main_source}" "${required}" offset)
    if(offset EQUAL -1)
        message(FATAL_ERROR "windows_typed_gui_missing:${required}")
    endif()
endforeach()

# The main task surface projects Source state and authorization instead of borrowing Receiver
# readiness, while the separate mirror owns presentation, Stop, fullscreen and input effects.
file(READ "${home}" home_source)
foreach(required IN ITEMS
        "if (page_ == WindowsHomePage::send)"
        "if (!sourceAllowed_) return"
        "return windows_source_state_text(source_)"
        "receiver_.shows_video()"
        "receiver_.listenerReady"
        "WS_EX_CONTROLPARENT"
        "WS_TABSTOP")
    string(FIND "${home_source}" "${required}" offset)
    if(offset EQUAL -1)
        message(FATAL_ERROR "windows_home_consumer_missing:${required}")
    endif()
endforeach()

file(READ "${mirror_header}" mirror_header_source)
foreach(required IN ITEMS "WindowsReceiverView view_" "WindowsWindowController controller_"
        "WindowsPhoneControl phone_")
    string(FIND "${mirror_header_source}" "${required}" offset)
    if(offset EQUAL -1)
        message(FATAL_ERROR "windows_mirror_owner_missing:${required}")
    endif()
endforeach()
file(READ "${mirror}" mirror_source)
foreach(required IN ITEMS
        "window_=CreateWindowExW(" "view_.paint(window_,dc,bounds,r.presentation->snapshot()"
        "windows_product_composition()" "controller_.model().exit_affordance_visible()"
        "case WM_CLOSE: stop_and_hide()" "case kStop: stop_and_hide()"
        "r.inputHost->release(\"mirror_closed\")" "ShowWindow(window_, SW_HIDE)"
        "if (stop_) stop_()" "wp==VK_F11" "wp==VK_ESCAPE && !windowed"
        "controller_.model().hit_exit_affordance" "controller_.model().press_escape()"
        "controller_.model().press_f11(state)" "ReceiverWindowCommand::none) return"
        "SetMenu(window_, command==ReceiverWindowCommand::enterFullscreen ? nullptr : menu_)"
        "r.inputHost->release(\"fullscreen_changed\")" "controller_.apply(window_,command)"
        "WM_GETMINMAXINFO" "WM_DPICHANGED" "WM_KILLFOCUS" "focus_lost()"
        "complete_driver_release(wp,lp)" "connection_lost(wp)"
        "!facts.peer.phone_authorized()" "!facts.geometryRevision" "!facts.focused"
        "phone_.opted_in()" "Streaming 仅说明画面状态，不代表控制已开启")
    string(FIND "${mirror_source}" "${required}" offset)
    if(offset EQUAL -1)
        message(FATAL_ERROR "windows_mirror_consumer_missing:${required}")
    endif()
endforeach()
foreach(forbidden IN ITEMS "onStatus" "post_status" "kStatusMessage" "gStatus")
    string(FIND "${mirror_source}" "${forbidden}" offset)
    if(NOT offset EQUAL -1)
        message(FATAL_ERROR "windows_mirror_state_driven_by_string:${forbidden}")
    endif()
endforeach()

file(READ "${phone_control}" phone_source)
foreach(required IN ITEMS "WM_KILLFOCUS" "VK_ESCAPE" "VK_RMENU"
        "cancel(window, host, \"phone_control_released\")" "host->release(reason)")
    string(FIND "${phone_source}" "${required}" offset)
    if(offset EQUAL -1)
        message(FATAL_ERROR "windows_mirror_control_release_missing:${required}")
    endif()
endforeach()
file(READ "${phone_control_binding}" phone_binding_source)
foreach(required IN ITEMS
        "binding.negotiated && binding.intentV2"
        "binding.inputPolicy == CapabilityIntentV2InputPolicy::remote_control"
        "binding.peerProfile == expected"
        "SC_COLLABORATION_INTENT_BIT_INPUT_REMOTE_CONTROL")
    string(FIND "${phone_binding_source}" "${required}" offset)
    if(offset EQUAL -1)
        message(FATAL_ERROR "windows_phone_control_authority_missing:${required}")
    endif()
endforeach()
foreach(required IN ITEMS
        "return inputReturnSupported && input == ReceiverInputState::remote"
        "copy.footer = snapshot.right_alt_hint_visible()")
    string(FIND "${model_impl_source}" "${required}" offset)
    if(offset EQUAL -1)
        message(FATAL_ERROR "windows_control_hint_not_conditioned:${required}")
    endif()
endforeach()
foreach(forbidden IN ITEMS "onStatus" "post_status" "kStatusMessage" "gStatus")
    string(FIND "${main_source}" "${forbidden}" offset)
    if(NOT offset EQUAL -1)
        message(FATAL_ERROR "windows_gui_state_driven_by_string:${forbidden}")
    endif()
endforeach()

# Check each producer so that reading an event in the GUI mailbox cannot
# satisfy the assertion for the native code that must emit it.
function(require_presentation_owner owner)
    file(READ "${owner}" contents)
    string(FIND "${contents}" "onStatus" runtime_status_offset)
    if(NOT runtime_status_offset EQUAL -1)
        message(FATAL_ERROR "windows_runtime_still_publishes_string_status:${owner}")
    endif()
    foreach(required IN LISTS ARGN)
        string(FIND "${contents}" "${required}" offset)
        if(offset EQUAL -1)
            message(FATAL_ERROR "windows_runtime_fact_not_typed:${owner}:${required}")
        endif()
    endforeach()
endfunction()
require_presentation_owner("${listener}"
    "ReceiverPresentationFact::listenerBinding"
    "ReceiverPresentationFact::listenerListening"
    "ReceiverPresentationFact::listenerRetryScheduled")
require_presentation_owner("${admission}" "ReceiverPresentationFact::admissionAwaitingApproval")
require_presentation_owner("${server}"
    "ReceiverPresentationFact::admissionAccepted"
    "ReceiverPresentationFact::admissionApproved"
    "ReceiverPresentationFact::admissionRejected"
    "ReceiverPresentationFact::sessionAuthenticating"
    "ReceiverPresentationFact::capabilityCommitted"
    "ReceiverPresentationFact::sessionReady"
    "ReceiverPresentationFact::sessionClosed"
    "ReceiverPresentationFact::sessionFailed"
    "ReceiverPresentationFact::mediaConfigured")
require_presentation_owner("${main}" "ReceiverPresentationFact::mediaProgress")
require_presentation_owner("${video_pipeline}"
    "if (value.generation != progressCallbackGeneration_.load()) return"
    "if (session != 0 && onProgress_) onProgress_(session, value)")
require_presentation_owner("${runtime}"
    ".fact = ReceiverPresentationFact::mediaProgress"
    ".revision = progress.revision"
    "ReceiverPresentationFact::mediaHealthy"
    "ReceiverPresentationFact::mediaDegraded"
    "auto* consentOwnerState = &context.consentOwnerWindow"
    "if (!is_current_process_window(consentOwnerWindow)) return false"
    "MB_YESNO | MB_ICONQUESTION | MB_DEFBUTTON2"
    "consentOwnerWindow, prompt.c_str(), composition.productName, flags\n        ) == IDYES"
    "make_windows_receiver_approval_callback(context)")
file(READ "${product_bootstrap}" product_bootstrap_source)
string(REGEX MATCHALL "CreateWindowExW\\(" create_window_calls "${product_bootstrap_source}")
list(LENGTH create_window_calls create_window_count)
if(NOT create_window_count EQUAL 1)
    message(FATAL_ERROR "windows_gui_must_create_exactly_one_main_window:${create_window_count}")
endif()

file(READ "${view}" view_source)
file(READ "${theme}" theme_source)
foreach(required IN ITEMS
        "surfaceRgb"
        "outlineRgb"
        "primaryTextRgb"
        "secondaryTextRgb"
        "successRgb"
        "waitingRgb"
        "busyRgb"
        "radiusLarge")
    string(FIND "${theme_source}" "${required}" token_offset)
    string(FIND "${view_source}" "theme::${required}" use_offset)
    if(token_offset EQUAL -1 OR use_offset EQUAL -1)
        message(FATAL_ERROR "windows_shared_theme_token_not_active:${required}")
    endif()
endforeach()

foreach(module IN ITEMS
        "${main}" "${runtime}" "${model_impl}" "${layout}" "${view}" "${home}" "${mirror}"
        "${mirror_header}" "${phone_control}" "${window_controller}"
        "${video_pipeline}" "${progress_driver}")
    file(STRINGS "${module}" module_lines)
    list(LENGTH module_lines module_line_count)
    if(module_line_count GREATER 500)
        message(FATAL_ERROR "windows_presentation_module_over_500:${module}:${module_line_count}")
    endif()
endforeach()

message(STATUS "ok: Windows Standard GUI renders a typed main and independent mirror from shared tokens")
