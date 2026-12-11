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
set(commercial_runtime_fixture
    "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/tests/commercial_runtime_product_fixture.cmake")

foreach(required_file IN ITEMS
        "${standard_source}" "${standard_source_role}" "${common_header}"
        "${version_header}" "${standard_resource}" "${source_runtime}"
        "${product_admission}"
        "${artifact_gate}" "${observer_gate}" "${sign_gate}" "${msix_builder}"
        "${removed_code_gate}"
        "${core_symbols_file}" "${core_symbols_module}" "${removed_tokens}"
        "${commercial_runtime_fixture}"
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
        "windows_source_product_authorized"
        "CngSourceAuthenticator"
        "windows_stable_peer_id"
        "peerCredentialDirectory")
    require_text("${source_runtime_contents}" "${required}"
        "windows_standard_source_runtime_missing")
endforeach()
file(READ "${product_admission}" product_admission_contents)
foreach(required IN ITEMS
        "CommercialRuntimeGrant::allDevice"
        "windows_commercial_access_listener_allowed(snapshot.listenerFence)"
        "windows_gui_receiver_access_allowed(windows_commercial_access().snapshot())")
    require_text("${product_admission_contents}" "${required}"
        "windows_standard_admission_missing")
endforeach()
forbid_text("${product_admission_contents}" "CommercialRuntimeGrant::supporter"
    "windows_supporter_grant_unlocks_source")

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
        "WindowsProductAuthorization::commercial"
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
        "SC_WINDOWS_RELEASE_BUILD \"1\""
        "SC_WINDOWS_FILE_VERSION 1,0,0,1"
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
        "superconnect_windows_commercial_runtime_tests"
        "superconnect_windows_commercial_runtime_product_fixture"
        "src/win/windows_commercial_runtime.cpp"
        "src/win/windows_commercial_runtime_platform.cpp"
        "DESTINATION . RENAME commercial-runtime-config.json"
        "DESTINATION . RENAME commercial-runtime-trust-config.json"
        "superconnect_windows_product_artifacts" "release_core_symbols.txt"
        "superconnect_export_release_core_symbols")
    require_text("${cmake_contents}" "${required}" "windows_standard_cmake_missing")
endforeach()

file(READ "${standard_source}" standard_receiver_contents)
foreach(forbidden IN ITEMS SC_CAPABILITY_BIT_MEDIA_HOST MEDIA_HOST)
    forbid_text("${standard_receiver_contents}" "${forbidden}"
        "windows_standard_composition_advertises_source")
endforeach()

file(READ "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/win/windows_commercial_access.hpp"
    commercial_access_header_contents)
foreach(required IN ITEMS WindowsCommercialAccess WindowsListenerFence deviceProofCompleted)
    require_text("${commercial_access_header_contents}" "${required}"
        "windows_commercial_access_contract_missing")
endforeach()
file(READ "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/win/windows_commercial_access.cpp"
    commercial_access_source_contents)
file(READ "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/win/windows_commercial_access_platform.cpp"
    commercial_access_platform_source_contents)
file(READ "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/win/windows_commercial_storage.cpp"
    commercial_storage_source_contents)
string(APPEND commercial_access_source_contents
    "\n${commercial_access_platform_source_contents}\n${commercial_storage_source_contents}")
foreach(required IN ITEMS verify_commercial_grant CryptProtectData listener_allowed
        "account-deletion.fence" loadAccountDeletionFence
        storeAccountDeletionFence clearAccountDeletionFence)
    require_text("${commercial_access_source_contents}" "${required}"
        "windows_commercial_access_implementation_missing")
endforeach()
foreach(required IN ITEMS
        "windows_commercial_fence_owner().issue()"
        "restore_cached_grant(*fence"
        "return fence;")
    require_text("${commercial_access_source_contents}" "${required}"
        "windows_commercial_access_fence_owner_missing")
endforeach()
file(READ "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/win/windows_receiver_server.cpp"
    receiver_server_contents)
file(READ "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/win/windows_receiver_listener.cpp"
    receiver_listener_contents)
# Both internal and Standard builds use the listener gate. Check the consumer
# separately from the commercial fence supplied by the Standard runtime.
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
        sc_commercial_grant_verify_v1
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
file(READ "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/win/windows_commercial_composition.cpp"
    commercial_composition_contents)
file(READ "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/win/windows_commercial_composition.hpp"
    commercial_composition_header_contents)
file(READ "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/win/windows_commercial_account_deletion.cpp"
    commercial_account_deletion_contents)
file(READ "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/win/windows_commercial_account_deletion.hpp"
    commercial_account_deletion_header_contents)
file(READ "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/win/windows_receiver_runtime.cpp"
    receiver_runtime_contents)
string(REGEX REPLACE "[ \t\r\n]+" " " runtime "${receiver_runtime_contents}")
foreach(required IN ITEMS
        "!context.presentation || context.server || !windows_receiver_product_authorized()"
        [[if (runtime.authorization == WindowsProductAuthorization::commercial) {
            commercialFence = windows_commercial_access().snapshot().listenerFence;
        }]]
        [[std::move(callbacks), std::move(authenticator),
        [authorization = runtime.authorization, commercialFence] {
            if (authorization == WindowsProductAuthorization::g1MacPeerInternal
                || authorization == WindowsProductAuthorization::windowsLinuxDevelopmentInternal) {
                return windows_receiver_product_authorized();
            }
            return authorization == WindowsProductAuthorization::commercial
                && windows_commercial_access_listener_allowed(commercialFence);
        }]])
    string(REGEX REPLACE "[ \t\r\n]+" " " required "${required}")
    require_text("${runtime}" "${required}" "windows_receiver_commercial_gate_missing")
endforeach()
file(READ "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/win/windows_single_instance.cpp"
    single_instance_contents)
file(READ "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/win/windows_activation_view_native.cpp"
    activation_view_native_contents)
file(READ "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/win/windows_commercial_http.cpp"
    commercial_http_contents)
file(READ "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/win/windows_commercial_runtime.cpp"
    commercial_runtime_contents)
file(READ "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/win/windows_commercial_runtime_composition.cpp"
    commercial_runtime_composition_contents)
file(READ "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/win/windows_commercial_runtime_platform.cpp"
    commercial_runtime_platform_contents)
file(READ "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/win/windows_commercial_device_proof_platform.cpp"
    commercial_device_proof_contents)
string(APPEND main_contents
    "\n${product_main_contents}"
    "\n${commercial_composition_contents}\n${commercial_composition_header_contents}"
    "\n${commercial_account_deletion_contents}"
    "\n${commercial_account_deletion_header_contents}"
    "\n${receiver_runtime_contents}"
    "\n${single_instance_contents}\n${activation_view_native_contents}"
    "\n${commercial_http_contents}\n${commercial_runtime_contents}"
    "\n${commercial_runtime_composition_contents}\n${commercial_runtime_platform_contents}"
    "\n${commercial_device_proof_contents}")
require_text("${main_contents}" "windows_product_composition" "windows_gui_does_not_consume_product_composition")
foreach(required IN ITEMS
        "restore_cached_grant()"
        "windows_commercial_access().snapshot()"
        "listenerFence"
        "windows_email_activation_client().snapshot()"
        "gActivationView.update_controls"
        "request_email_code(" "verify_email_code(" "open_checkout("
        "deleteAccountControl" "kWindowsAccountManagementLabel" "manage_account()"
        "kWindowsAccountDeletionConfirmation" "delete_account()"
        "windows_load_checkout_reference()" "reconcile_commercial_runtime"
        "begin_windows_receiver_stop_async" "kReceiverStoppedMessage"
        "/v1/account/email/code" "/v1/account/email/session" "/v1/account/delete"
        "/v1/store/verify" "/v1/device/challenge"
        "/v1/device/enroll" "/v1/grants/refresh"
        "{\"confirm\":true}" "result.body.empty()"
        "claim_account_deletion_completion"
        "begin_account_deletion_cleanup()" "finish_account_deletion_cleanup("
        "accountDeletionInFlight_" "windows_checkout_callback_may_persist("
        "windows_store_checkout_reference(*transaction)"
        "windows_clear_checkout_reference()"
        "server = std::move(context.server)" "video = std::move(context.video)"
        "windows_platform_sign_device_proof"
        "CommandLineToArgvW" "GetCommandLineW"
        "argumentCount == 1" "argumentCount == 2"
        "CreateMutexW" "ERROR_ALREADY_EXISTS" "SendMessageTimeoutW"
        "WM_COPYDATA" "COPYDATASTRUCT"
        "consume_checkout_callback_wide(callback)"
        "activation.state == EmailActivationState::accountAuthenticated"
        "ShellExecuteW" "serviceOrigin + \"/checkout\""
        "Authorization: " "URL_COMPONENTS"
        "dwHostNameLength" "dwUrlPathLength" "dwExtraInfoLength")
    require_text("${main_contents}" "${required}" "windows_native_projection_or_fence_missing")
endforeach()
foreach(required IN ITEMS
        "sc_commercial_client_create_v1" "sc_commercial_client_perform_v1"
        "sc_commercial_device_proof_signing_message_v1"
        "sc_commercial_client_accept_device_proof_v1"
        "commercial_runtime_foreground_returned"
        "windows_platform_sign_commercial_runtime_message"
        "windows_commercial_access().accept_signed_grant")
    require_text("${main_contents}" "${required}"
        "windows_commercial_runtime_product_consumer_missing")
endforeach()
forbid_text("${cmake_contents}"
    "SUPERCONNECT_WINDOWS_COMMERCIAL_RUNTIME_LIBRARY_SHA256"
    "windows_commercial_runtime_artifact_hash_became_policy")
forbid_text("${cmake_contents}"
    "add_custom_command(TARGET superconnect_windows_standard POST_BUILD"
    "windows_commercial_runtime_config_pollutes_test_directory")
file(READ "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/win/receiver_main.cpp"
    receiver_main_only_contents)
foreach(forbidden IN ITEMS WinHttpSendRequest windows_commercial_access_revoke
        windows_clear_checkout_reference)
    forbid_text("${receiver_main_only_contents}" "${forbidden}"
        "windows_account_deletion_blocks_ui_thread_effect")
endforeach()
foreach(forbidden IN ITEMS
        "kCommercialFence"
        "paint_windows_commercial_locked"
        "WindowsListenerFence{1, 1}"
        "start_get(" "HKEY_CURRENT_USER" "RegCreateKey" "RegOpenKey")
    forbid_text("${main_contents}" "${forbidden}"
        "windows_synthetic_commercial_fence_or_view_retained")
endforeach()
foreach(forbidden IN ITEMS edition_authorized_capabilities SC_CAPABILITY_BIT_)
    forbid_text("${main_contents}" "${forbidden}" "windows_gui_contains_product_policy")
endforeach()

file(READ "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/win/windows_receiver_view.cpp"
    receiver_view_contents)
foreach(required IN ITEMS "receiverAuthorized" "project_windows_gui")
    require_text("${receiver_view_contents}" "${required}"
        "windows_authorized_view_snapshot_missing")
endforeach()
foreach(forbidden IN ITEMS
        "EmailActivationState::authorized" ".receiverAuthorized = true"
        "windows_commercial_access().snapshot()")
    forbid_text("${receiver_view_contents}" "${forbidden}"
        "windows_authorized_view_hard_codes_activation")
endforeach()

file(READ "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/win/windows_commercial_fence.cpp"
    commercial_fence_contents)
require_text("${commercial_fence_contents}" "WindowsCommercialFenceOwner::issue"
    "windows_platform_fence_owner_missing")
file(READ "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/win/windows_activation_view_native.cpp"
    activation_view_native_contents)
require_text("${activation_view_native_contents}" "windows_activation_render_model"
    "windows_native_activation_projection_missing")

message(STATUS "ok: Windows Standard commercial composition remains fail-closed and isolated")
