cmake_minimum_required(VERSION 3.24)

if(NOT DEFINED SUPERCONNECT_WINDOWS_SOURCE_DIR)
    message(FATAL_ERROR "windows_g1_mac_peer_internal_fixture_missing_source")
endif()

set(cmake_source "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/CMakeLists.txt")
set(header "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/product/windows_product_composition.hpp")
set(standard "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/product/standard_composition.cpp")
set(internal "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/product/g1_mac_peer_internal_composition.cpp")
set(resource "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/product/g1_mac_peer_internal.rc")
set(admission "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/win/windows_product_admission.cpp")
set(receiver "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/win/windows_receiver_runtime.cpp")
set(source "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/win/windows_source_product_runtime.cpp")
set(identity "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/win/windows_receiver_identity.cpp")
set(main "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/win/receiver_main.cpp")
set(receiver_auth "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/win/cng_receiver_authenticator.cpp")
set(source_store "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/win/windows_peer_secret_store.cpp")

foreach(required_file IN ITEMS
        "${cmake_source}" "${header}" "${standard}" "${internal}" "${resource}"
        "${admission}" "${receiver}" "${source}" "${identity}" "${main}"
        "${receiver_auth}" "${source_store}")
    if(NOT EXISTS "${required_file}")
        message(FATAL_ERROR "windows_g1_mac_peer_internal_missing_file:${required_file}")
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

file(READ "${cmake_source}" cmake_contents)
foreach(required IN ITEMS
        "option(SUPERCONNECT_BUILD_WINDOWS_G1_MAC_PEER_INTERNAL"
        "SUPERCONNECT_BUILD_WINDOWS_G1_MAC_PEER_INTERNAL"
        "add_superconnect_windows_product(superconnect_windows_g1_mac_peer_internal"
        "src/product/g1_mac_peer_internal_composition.cpp"
        "src/product/g1_mac_peer_internal.rc"
        "OUTPUT_NAME \"superconnect-g1-mac-peer-internal\""
        "SUPERCONNECT_WINDOWS_G1_MAC_PEER_INTERNAL=1")
    require_text("${cmake_contents}" "${required}"
        "windows_g1_mac_peer_internal_cmake_missing")
endforeach()
forbid_text("${cmake_contents}"
    "install(TARGETS superconnect_windows_g1_mac_peer_internal"
    "windows_g1_mac_peer_internal_public_install_forbidden")

file(READ "${standard}" standard_contents)
foreach(required IN ITEMS
        "WindowsProductAuthorization::commercial"
        "L\"Software\\\\Superconnect\""
        "L\"Superconnect\\\\Peers\""
        ".internalTest = false"
        "sc_windows_standard_composition_v1")
    require_text("${standard_contents}" "${required}"
        "windows_standard_separation_missing")
endforeach()
foreach(forbidden IN ITEMS
        "G1MacPeer" "g1MacPeerInternal"
        "sc_windows_g1_mac_peer_internal_composition_v1")
    forbid_text("${standard_contents}" "${forbidden}"
        "windows_internal_identity_leaked_into_standard")
endforeach()

file(READ "${internal}" internal_contents)
foreach(required IN ITEMS
        ".internalTest = true"
        "WindowsProductAuthorization::g1MacPeerInternal"
        "Superconnect G1 Mac Peer Internal"
        "superconnect-g1-mac-peer-internal.exe"
        "Software\\\\Superconnect\\\\Internal\\\\G1MacPeer"
        "Superconnect\\\\Internal\\\\G1MacPeer\\\\Peers"
        "sc_windows_g1_mac_peer_internal_composition_v1")
    require_text("${internal_contents}" "${required}"
        "windows_g1_mac_peer_internal_identity_missing")
endforeach()
foreach(forbidden IN ITEMS
        "sc_windows_standard_composition_v1"
        "SC-LICENSE" "grant.bin" "all-device" "supporter"
        "macOS" "MacBook" "peerPlatform")
    forbid_text("${internal_contents}" "${forbidden}"
        "windows_g1_mac_peer_internal_forbidden_authority")
endforeach()

file(READ "${admission}" admission_contents)
foreach(required IN ITEMS
        "internal_composition_valid()"
        "windows_product_uses_commercial_authorization()"
        "windows_gui_receiver_access_allowed(windows_commercial_access().snapshot())"
        "CommercialRuntimeGrant::allDevice"
        "windows_commercial_access_listener_allowed(snapshot.listenerFence)")
    require_text("${admission_contents}" "${required}"
        "windows_product_admission_boundary_missing")
endforeach()

file(READ "${main}" main_contents)
foreach(required IN ITEMS
        "windows_product_uses_commercial_authorization()"
        "gActivationView.hide_controls()"
        "windows_receiver_product_authorized()"
        "windows_source_product_authorized()")
    require_text("${main_contents}" "${required}"
        "windows_g1_mac_peer_internal_gui_admission_missing")
endforeach()
foreach(forbidden IN ITEMS "peerPlatform" "peerDisplayName" "SC-LICENSE" "grant.bin")
    forbid_text("${admission_contents}" "${forbidden}"
        "windows_internal_admission_trusts_peer_or_fakes_grant")
endforeach()

file(READ "${receiver}" receiver_contents)
file(READ "${source}" source_contents)
file(READ "${identity}" identity_contents)
file(READ "${receiver_auth}" receiver_auth_contents)
file(READ "${source_store}" source_store_contents)
string(CONCAT namespace_consumers
    "${receiver_contents}\n${source_contents}\n${identity_contents}\n"
    "${receiver_auth_contents}\n${source_store_contents}")
foreach(required IN ITEMS
        "peerSettingsRegistryPath" "peerSettingsValueName" "peerCredentialDirectory"
        "windows_stable_peer_id(" "credential_root(" "WindowsPeerSecretStore(")
    require_text("${namespace_consumers}" "${required}"
        "windows_internal_namespace_consumer_missing")
endforeach()

message(STATUS "ok: Windows private G1 Mac-peer composition is isolated from Standard")
