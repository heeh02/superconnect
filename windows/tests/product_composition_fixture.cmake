cmake_minimum_required(VERSION 3.24)

if(NOT DEFINED SUPERCONNECT_WINDOWS_SOURCE_DIR)
    message(FATAL_ERROR "windows_product_composition_fixture_missing_source")
endif()

set(product_dir "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/product")
set(standard_source "${product_dir}/standard_composition.cpp")
set(standard_source_role "${product_dir}/standard_source_composition.cpp")
set(common_header "${product_dir}/windows_product_composition.hpp")
set(version_header "${product_dir}/release_version.rc.h")
set(standard_resource "${product_dir}/standard.rc")
set(artifact_gate "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/tests/check_product_artifacts.ps1")
set(observer_gate "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/tests/check_core_abi_observer_products.ps1")
set(sign_gate "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/tests/sign_ci_artifacts.ps1")
set(msix_builder "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/build-store-msix.ps1")
set(removed_code_gate "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/tests/removed_code_map_evidence.ps1")
set(core_symbols_file "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/release_core_symbols.txt")
set(core_symbols_module "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/cmake/ReleaseCoreSymbols.cmake")
set(source_runtime
    "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/win/windows_source_product_runtime.cpp")
set(product_admission
    "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/win/windows_product_admission.cpp")
set(removed_tokens "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/tests/removed_core_abi_forbid_tokens.txt")
foreach(required_file IN ITEMS
        "${standard_source}" "${standard_source_role}" "${common_header}"
        "${version_header}" "${standard_resource}" "${source_runtime}"
        "${product_admission}"
        "${artifact_gate}" "${observer_gate}" "${sign_gate}" "${msix_builder}"
        "${removed_code_gate}"
        "${core_symbols_file}" "${core_symbols_module}" "${removed_tokens}"
        "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/tests/removed_code_link_map_fixture.cmake")
    if(NOT EXISTS "${required_file}")
        message(FATAL_ERROR "windows_product_composition_missing_file:${required_file}")
    endif()
endforeach()

foreach(retired_file IN ITEMS free_composition.cpp vip_composition.cpp free.rc vip.rc)
    if(EXISTS "${product_dir}/${retired_file}")
        message(FATAL_ERROR "windows_retired_product_file_restored:${retired_file}")
    endif()
endforeach()

function(require_text text token error_prefix)
    string(FIND "${text}" "${token}" offset)
    if(offset EQUAL -1)
        message(FATAL_ERROR "${error_prefix}:${token}")
    endif()
endfunction()

function(forbid_text text token error_prefix)
    string(FIND "${text}" "${token}" offset)
    if(NOT offset EQUAL -1)
        message(FATAL_ERROR "${error_prefix}:${token}")
    endif()
endfunction()

file(READ "${standard_source_role}" standard_source_role_contents)
foreach(required IN ITEMS
        "WindowsSourceProductComposition"
        "windows_source_product_composition"
        "SC_CAPABILITY_BIT_MEDIA_HOST"
        "SC_CAPABILITY_BIT_PROJECTION_MIRROR"
        "SC_CAPABILITY_BIT_TRANSPORT_TCP"
        "SC_COLLABORATION_INTENT_BIT_ROLE_SOURCE"
        "SC_COLLABORATION_INTENT_BIT_INPUT_VIEW_ONLY")
    require_text("${standard_source_role_contents}" "${required}"
        "windows_standard_source_composition_missing")
endforeach()

file(READ "${source_runtime}" source_runtime_contents)
foreach(required IN ITEMS
        "source_profile_supported"
        "windows_product_runtime_composition"
        "!windows_product_profile_valid() || !source_profile_supported(source)"
        "CngSourceAuthenticator"
        "windows_stable_peer_id"
        "peerCredentialDirectory")
    require_text("${source_runtime_contents}" "${required}"
        "windows_standard_source_runtime_missing")
endforeach()
file(READ "${product_admission}" product_admission_contents)
foreach(required IN ITEMS
        "standard_composition_valid()"
        "runtime.profile == WindowsRuntimeProfile::standard"
        "runtime.receiverPort == 8888"
        "!runtime.receiverLoopbackOnly"
        "windows_product_profile_valid()")
    require_text("${product_admission_contents}" "${required}"
        "windows_standard_admission_missing")
endforeach()

file(READ "${standard_source}" standard_contents)
foreach(required IN ITEMS
        "WindowsProductEdition::standard"
        "SC_CAPABILITY_BIT_MEDIA_RECEIVER"
        "SC_CAPABILITY_BIT_PROJECTION_EXTEND"
        "SC_CAPABILITY_BIT_PROJECTION_MIRROR"
        "SC_CAPABILITY_BIT_PROJECTION_PRIMARY"
        "SC_CAPABILITY_BIT_TRANSPORT_TCP"
        "SC_COLLABORATION_INTENT_BIT_INPUT_REMOTE_CONTROL"
        "SC_COLLABORATION_INTENT_BIT_INPUT_VIEW_ONLY"
        ".internalTest = false"
        "WindowsRuntimeProfile::standard"
        "L\"Software\\\\Superconnect\""
        "L\"Superconnect\\\\Peers\""
        "sc_windows_standard_composition_v1"
        "L\"Superconnect\""
        "L\"superconnect.exe\"")
    require_text("${standard_contents}" "${required}" "windows_standard_composition_missing")
endforeach()
string(TOLOWER "${standard_contents}" standard_lower)
foreach(forbidden IN ITEMS free vip entitlement udp relay dev_unlock)
    forbid_text("${standard_lower}" "${forbidden}" "windows_standard_composition_retains_tier")
endforeach()

file(READ "${common_header}" header_contents)
foreach(required IN ITEMS "standard = 1" "sc_windows_product_composition_api_v1"
        "sc_windows_standard_composition_v1")
    require_text("${header_contents}" "${required}" "windows_standard_header_missing")
endforeach()
foreach(forbidden IN ITEMS free vip entitlementBoundary)
    forbid_text("${header_contents}" "${forbidden}" "windows_standard_header_retains_tier")
endforeach()

file(READ "${version_header}" version_contents)
foreach(required IN ITEMS
        "SC_WINDOWS_RELEASE_VERSION \"1.0.0\""
        "SC_WINDOWS_RELEASE_BUILD \"3\""
        "SC_WINDOWS_FILE_VERSION 1,0,0,3"
        "SC_WINDOWS_PRODUCT_VERSION_STRING \"1.0.0\\0\"")
    require_text("${version_contents}" "${required}" "windows_standard_version_missing")
endforeach()

file(READ "${standard_resource}" resource_contents)
foreach(required IN ITEMS
        "#include \"release_version.rc.h\"" "FileDescription\", \"Superconnect\\0" "superconnect.exe"
        "ProductName\", \"Superconnect\\0" "InternalName\", \"superconnect\\0"
        "SC_WINDOWS_FILE_VERSION" "SC_WINDOWS_PRODUCT_VERSION")
    require_text("${resource_contents}" "${required}" "windows_standard_resource_missing")
endforeach()

file(READ "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/CMakeLists.txt" cmake_contents)
foreach(required IN ITEMS
        "add_superconnect_windows_product(superconnect_windows_standard"
        "src/product/standard_composition.cpp" "src/product/standard.rc"
        "src/product/standard_source_composition.cpp"
        "src/win/windows_source_product_runtime.cpp"
        "OUTPUT_NAME \"superconnect\"" "COMPONENT superconnect_standard"
        "-StandardExe" "-StandardMap" "/MAP:"
        "superconnect_windows_standard_composition_tests"
        "superconnect_windows_product_artifacts" "release_core_symbols.txt"
        "superconnect_export_release_core_symbols")
    require_text("${cmake_contents}" "${required}" "windows_standard_cmake_missing")
endforeach()

file(READ "${standard_source}" standard_receiver_contents)
foreach(forbidden IN ITEMS SC_CAPABILITY_BIT_MEDIA_HOST MEDIA_HOST)
    forbid_text("${standard_receiver_contents}" "${forbidden}"
        "windows_standard_composition_advertises_source")
endforeach()

file(READ "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/win/windows_receiver_server.cpp"
    receiver_server_contents)
file(READ "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/win/windows_receiver_listener.cpp"
    receiver_listener_contents)
# All profiles check the selected listener and peer store before accepting a connection.
require_text("${receiver_server_contents}" "listenerGate_(std::move(listenerGate))"
    "windows_receiver_listener_gate_missing")
string(REGEX REPLACE "[ \t\r\n]+" " " listener "${receiver_listener_contents}")
foreach(required IN ITEMS
        [[if (!listenerGate_ || !listenerGate_()) {
            log("receiver admission is not authorized; listener remains closed");
            present(ReceiverPresentationFact::listenerFailed);
            return false;
        }]]
        [[const auto close_for_listener_gate = [this] {
            if (listenerGate_ && listenerGate_()) return false;
            fail_listener_closed();
            shutdown_stream(clientStream_.load());
            running_ = false;
            queueReady_.notify_all();
            return true;
        };]]
        [[if (close_for_listener_gate()) {
            if (listenerLifecycle_) listenerLifecycle_->stop();
            return;
        }
        listenerLifecycle_->start();]]
        "if (close_for_listener_gate()) break;"
        "if ((!listenerGate_ || !listenerGate_()) || route != ListenerRoute::wired"
        [[if (!listenerGate_ || !listenerGate_()) {
            shutdown_stream(stream);
            static_cast<void>(sc_transport_stream_free_v1(stream));
            fail_listener_closed();
            running_ = false;
            return;
        }]])
    string(REGEX REPLACE "[ \t\r\n]+" " " required "${required}")
    require_text("${listener}" "${required}" "windows_receiver_listener_gate_missing")
endforeach()
foreach(forbidden IN ITEMS
        superconnect_windows_free superconnect_windows_vip
        src/product/free_composition.cpp src/product/vip_composition.cpp
        src/product/free.rc src/product/vip.rc -FreeExe -VipExe -FreeMap -VipMap)
    forbid_text("${cmake_contents}" "${forbidden}" "windows_standard_cmake_retains_tier")
endforeach()

include("${core_symbols_module}")
superconnect_read_release_core_symbols(
    "${core_symbols_file}" release_core_symbols release_core_symbol_count)
if(release_core_symbol_count LESS 1)
    message(FATAL_ERROR "windows_release_core_symbol_fixture_empty")
endif()
foreach(required IN ITEMS sc_core_abi_version_v1 sc_core_abi_identity_v1 sc_frame_encode_v1
        sc_input_encode_v1 sc_video_meta_decode_v1 sc_auth_proof_verify_v1
        sc_auth_wire_encode_v1 sc_auth_wire_decode_v1
        sc_session_apply_v1 sc_capability_intent_wire_encode_v2
        sc_secure_connection_new_v1 sc_secure_connection_apply_session_v1
        sc_secure_connection_record_material_prepared_v1
        sc_secure_connection_records_activated_v1 sc_secure_connection_seal_frame_v1
        sc_secure_connection_push_v1 sc_secure_connection_next_inbound_v1
        sc_secure_connection_consume_inbound_v1
        sc_session_control_wire_encode_v1 sc_session_control_wire_decode_v1
        sc_session_hello_wire_encode_v1 sc_session_hello_wire_decode_v1
        sc_capability_wire_encode_v1 sc_capability_wire_decode_v1
        sc_input_reset_wire_encode_v1 sc_input_reset_wire_decode_v1
        sc_keyframe_request_wire_encode_v1 sc_keyframe_request_wire_decode_v1
        sc_video_config_wire_encode_v1 sc_video_config_wire_decode_v1
        sc_receiver_progress_wire_encode_v1 sc_receiver_progress_wire_decode_v1
        sc_receiver_presentation_snapshot_v1)
    list(FIND release_core_symbols "${required}" required_index)
    if(required_index EQUAL -1)
        message(FATAL_ERROR "windows_release_core_symbol_fixture_missing:${required}")
    endif()
endforeach()

file(READ "${core_symbols_module}" core_symbols_module_contents)
foreach(required IN ITEMS superconnect_read_release_core_symbols
        windows_release_core_symbols_require_msvc target_link_options "/EXPORT:")
    require_text("${core_symbols_module_contents}" "${required}" "windows_release_core_symbol_module_missing")
endforeach()

foreach(script IN ITEMS "${artifact_gate}" "${observer_gate}" "${sign_gate}"
        "${msix_builder}" "${removed_code_gate}")
    file(READ "${script}" script_contents)
    require_text("${script_contents}" "Standard" "windows_standard_artifact_script_missing")
    foreach(forbidden IN ITEMS FreeExe VipExe FreeMap VipMap superconnect_free superconnect_vip)
        forbid_text("${script_contents}" "${forbidden}" "windows_standard_artifact_script_retains_tier")
    endforeach()
endforeach()

foreach(sdk_lookup_script IN ITEMS "${artifact_gate}" "${sign_gate}" "${msix_builder}")
    file(READ "${sdk_lookup_script}" sdk_lookup_contents)
    foreach(required IN ITEMS
            "Get-ChildItem -LiteralPath $kitsRoot -Directory"
            "Sort-Object { [version]$_.Name } -Descending"
            "-PathType Leaf")
        require_text("${sdk_lookup_contents}" "${required}"
            "windows_sdk_tool_lookup_unbounded:${sdk_lookup_script}")
    endforeach()
    forbid_text("${sdk_lookup_contents}" "-Recurse"
        "windows_sdk_tool_lookup_recursive:${sdk_lookup_script}")
endforeach()
file(READ "${artifact_gate}" artifact_lookup_contents)
require_text("${artifact_lookup_contents}"
    "Get-ChildItem -LiteralPath $toolsRoot -Directory"
    "windows_msvc_tool_lookup_unbounded")

file(STRINGS "${removed_tokens}" forbidden_removed_core_abi_symbols)
list(LENGTH forbidden_removed_core_abi_symbols removed_count)
if(NOT removed_count EQUAL 15)
    message(FATAL_ERROR "windows_removed_core_abi_forbid_token_count")
endif()

file(READ "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/win/receiver_main.cpp" main_contents)
file(READ "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/win/windows_product_main.cpp"
    product_main_contents)
file(READ "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/win/windows_receiver_runtime.cpp"
    receiver_runtime_contents)
string(REGEX REPLACE "[ \t\r\n]+" " " runtime "${receiver_runtime_contents}")
foreach(required IN ITEMS
        "!context.presentation || context.server || !windows_product_profile_valid()"
        "std::move(callbacks), std::move(authenticator), windows_product_profile_valid"
        "make_windows_receiver_approval_callback(context, pairingWindow)" "runtime.peerCredentialDirectory"
        "context.server->start(runtime.receiverPort, runtime.receiverLoopbackOnly)")
    require_text("${runtime}" "${required}" "windows_receiver_profile_missing")
endforeach()
require_text("${product_main_contents}" "!superconnect::windows_product_profile_valid()"
    "windows_product_profile_validation_missing")
foreach(required IN ITEMS
        "gSourceController->blocks_receiver_start()"
        "begin_windows_receiver_stop_async("
        "if (!sourceBlocksReceiver && !gReceiverStopWorker.joinable())"
        "start_windows_receiver_if_ready(gMirror.hwnd(), runtime)"
        "make_windows_source_product_runtime(" "WTS_SESSION_LOCK" "PBT_APMSUSPEND")
    require_text("${main_contents}" "${required}" "windows_role_transition_missing")
endforeach()

foreach(forbidden IN ITEMS HKEY_CURRENT_USER RegCreateKey RegOpenKey
        edition_authorized_capabilities SC_CAPABILITY_BIT_)
    forbid_text("${main_contents}" "${forbidden}" "windows_gui_contains_product_policy")
endforeach()
file(READ "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/win/windows_receiver_view.cpp"
    receiver_view_contents)
foreach(required IN ITEMS "snapshot.phase" "snapshot.listenerReady" "project_windows_gui")
    require_text("${receiver_view_contents}" "${required}" "windows_view_snapshot_missing")
endforeach()

# Guard the public app against reintroducing an external activation dependency.
file(READ "${msix_builder}" msix_contents)
file(READ "${core_symbols_file}" exports)
string(CONCAT public_app "${cmake_contents}\n${exports}\n${main_contents}\n"
    "${product_main_contents}\n${product_admission_contents}\n${source_runtime_contents}\n"
    "${receiver_runtime_contents}\n${msix_contents}")
foreach(forbidden IN ITEMS "superconnect_commercial" "sc_commercial_" "commercial_sdk"
        "allDeviceAuthorized" "windows_commercial" "WindowsActivationView" "checkout"
        "windows.protocol" "WinHttpSendRequest")
    forbid_text("${public_app}" "${forbidden}" "windows_external_activation_dependency")
endforeach()

message(STATUS "ok: Windows Standard offers both roles with local pairing and isolated profiles")
