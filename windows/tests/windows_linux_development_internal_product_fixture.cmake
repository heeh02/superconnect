cmake_minimum_required(VERSION 3.24)

if(NOT DEFINED SUPERCONNECT_WINDOWS_SOURCE_DIR)
    message(FATAL_ERROR "windows_linux_development_internal_fixture_missing_source")
endif()

set(source_dir "${SUPERCONNECT_WINDOWS_SOURCE_DIR}")
set(cmake_source "${source_dir}/CMakeLists.txt")
set(header "${source_dir}/src/product/windows_product_composition.hpp")
set(dev_composition
    "${source_dir}/src/product/windows_linux_development_internal_composition.cpp")
set(standard "${source_dir}/src/product/standard_composition.cpp")
set(g1 "${source_dir}/src/product/g1_mac_peer_internal_composition.cpp")
set(resource "${source_dir}/src/product/windows_linux_development_internal.rc")
set(admission "${source_dir}/src/win/windows_product_admission.cpp")
set(receiver_runtime "${source_dir}/src/win/windows_receiver_runtime.cpp")
set(receiver_listener "${source_dir}/src/win/windows_receiver_listener.cpp")
set(transport_endpoint "${source_dir}/src/win/windows_transport_endpoint.cpp")
set(source_view "${source_dir}/src/win/windows_source_view.cpp")
set(product_main "${source_dir}/src/win/windows_product_main.cpp")
set(endpoint_parser "${source_dir}/src/win/windows_source_endpoint_text.cpp")
set(endpoint_parser_header "${source_dir}/src/win/windows_source_endpoint_text.hpp")
set(peer_store "${source_dir}/src/win/windows_peer_secret_store.cpp")
foreach(required_file IN ITEMS
        "${cmake_source}" "${header}" "${dev_composition}"
        "${standard}" "${g1}" "${resource}" "${admission}"
        "${receiver_runtime}" "${receiver_listener}"
        "${transport_endpoint}" "${source_view}"
        "${product_main}"
        "${endpoint_parser}" "${endpoint_parser_header}"
        "${peer_store}")
    if(NOT EXISTS "${required_file}")
        message(FATAL_ERROR "windows_linux_development_internal_missing_file:${required_file}")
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
require_text("${cmake_contents}"
    "option(SUPERCONNECT_BUILD_WINDOWS_LINUX_DEVELOPMENT_INTERNAL \"Build private opt-in Windows-Linux development executable\" OFF)"
    "windows_linux_development_internal_must_default_off")
foreach(required IN ITEMS
        "option(SUPERCONNECT_BUILD_WINDOWS_LINUX_DEVELOPMENT_INTERNAL"
        "private opt-in Windows-Linux development executable"
        "SUPERCONNECT_BUILD_WINDOWS_LINUX_DEVELOPMENT_INTERNAL"
        "add_superconnect_windows_product(superconnect_windows_linux_development_internal"
        "src/product/windows_linux_development_internal_composition.cpp"
        "src/product/windows_linux_development_internal.rc"
        "OUTPUT_NAME \"superconnect-windows-linux-development-internal\"")
    require_text("${cmake_contents}" "${required}"
        "windows_linux_development_internal_cmake_missing")
endforeach()
forbid_text("${cmake_contents}"
    "install(TARGETS superconnect_windows_linux_development_internal"
    "windows_linux_development_internal_public_install_forbidden")

require_text("${cmake_contents}"
    "add_executable(superconnect_windows_source_runtime_tests\n        tests/windows_source_runtime_tests.cpp\n        src/product/standard_composition.cpp\n        src/product/standard_source_composition.cpp"
    "windows_source_runtime_test_must_link_safe_standard_composition")
file(READ "${dev_composition}" dev_contents)
file(READ "${resource}" resource_contents)
foreach(required IN ITEMS
        "WindowsProductEdition::windowsLinuxDevelopmentInternal"
        "WindowsProductAuthorization::windowsLinuxDevelopmentInternal"
        "SC_CAPABILITY_BIT_PROJECTION_MIRROR"
        "SC_COLLABORATION_INTENT_BIT_SINK_WINDOWED"
        "SC_COLLABORATION_INTENT_BIT_INPUT_VIEW_ONLY"
        ".supportsInputReturn = false"
        ".internalTest = true"
        "Superconnect Windows-Linux Development (Internal)"
        "SuperconnectWindowsLinuxDevelopmentInternalWindow"
        "superconnect-windows-linux-development-internal.exe"
        "Software\\\\Superconnect\\\\Internal\\\\WindowsLinuxDevelopment"
        "Superconnect\\\\Internal\\\\WindowsLinuxDevelopment\\\\Peers"
        ".receiverPort = 8890"
        ".receiverLoopbackOnly = true"
        "Local\\\\Superconnect.Internal.WindowsLinuxDevelopment.SingleInstance.v1"
        "sc_windows_windows_linux_development_internal_composition_v1")
    require_text("${dev_contents}" "${required}"
        "windows_linux_development_internal_identity_missing")
endforeach()
foreach(required IN ITEMS
        "FileDescription"
        "Superconnect Windows-Linux Internal Development"
        "InternalName"
        "superconnect-windows-linux-development-internal"
        "OriginalFilename"
        "superconnect-windows-linux-development-internal.exe"
        "ProductName"
        "Superconnect Windows-Linux Development (Internal)")
    require_text("${resource_contents}" "${required}"
        "windows_linux_development_internal_resource_identity_missing")
endforeach()
foreach(forbidden IN ITEMS "WindowsProductAuthorization::commercial"
        "WindowsProductAuthorization::g1MacPeerInternal" "SC-LICENSE"
        "grant.bin" "Mac Peer")
    forbid_text("${dev_contents}" "${forbidden}"
        "windows_linux_development_internal_masquerades_or_fakes_authority")
endforeach()

file(READ "${standard}" standard_contents)
foreach(required IN ITEMS ".receiverPort = 8888" ".receiverLoopbackOnly = false"
        "Local\\\\Superconnect.Standard.SingleInstance.v1")
    require_text("${standard_contents}" "${required}"
        "windows_existing_standard_listener_changed")
endforeach()
file(READ "${g1}" g1_contents)
foreach(required IN ITEMS ".receiverPort = 8888" ".receiverLoopbackOnly = false"
        "Local\\\\Superconnect.Standard.SingleInstance.v1")
    require_text("${g1_contents}" "${required}"
        "windows_existing_g1_listener_changed")
endforeach()

file(READ "${admission}" admission_contents)
foreach(required IN ITEMS
        "windows_linux_development_composition_valid()"
        "runtime.receiverPort == 8890"
        "runtime.receiverLoopbackOnly"
        "runtime.singleInstanceMutexName"
        "windows_product_internal_test()")
    require_text("${admission_contents}" "${required}"
        "windows_linux_development_admission_missing")
endforeach()
file(READ "${source_dir}/src/win/windows_single_instance.cpp" single_instance_contents)
require_text("${single_instance_contents}" "CreateMutexW(nullptr, TRUE, ownedMutexName.c_str())"
    "windows_development_single_instance_namespace_not_composed")
file(READ "${product_main}" product_main_contents)
require_text("${product_main_contents}" "runtimeComposition.singleInstanceMutexName"
    "windows_development_app_mutex_not_composition_bound")
file(READ "${receiver_runtime}" receiver_runtime_contents)
foreach(required IN ITEMS
        "std::make_shared<CngReceiverAuthenticator>"
        "windows_pairing_confirmation_copy"
        "runtime.peerCredentialDirectory"
        "runtime.receiverPort, runtime.receiverLoopbackOnly"
        "WindowsProductAuthorization::windowsLinuxDevelopmentInternal"
        "windows_product_composition().supportsInputReturn")
    require_text("${receiver_runtime_contents}" "${required}"
        "windows_linux_development_runtime_wiring_missing")
endforeach()
file(READ "${receiver_listener}" listener_contents)
foreach(required IN ITEMS "listenLoopbackOnly_" "listenPort_"
        "windows_transport_listener_endpoint(")
    require_text("${listener_contents}" "${required}"
        "windows_linux_development_loopback_bind_missing")
endforeach()
file(READ "${transport_endpoint}" transport_endpoint_contents)
foreach(required IN ITEMS
        "if (loopbackOnly)"
        "endpoint.family = SC_TRANSPORT_FAMILY_IPV4"
        "endpoint.address[0] = 127"
        "endpoint.address[3] = 1"
        "endpoint.family = SC_TRANSPORT_FAMILY_IPV6")
    require_text("${transport_endpoint_contents}" "${required}"
        "windows_linux_development_loopback_bind_missing")
endforeach()
file(READ "${source_view}" source_view_contents)
string(FIND "${source_view_contents}" "if (!intent || !shareHandler_)" invalid_endpoint_gate)
string(FIND "${source_view_contents}" "shareHandler_(*intent)" share_dispatch)
if(invalid_endpoint_gate EQUAL -1 OR share_dispatch EQUAL -1
   OR invalid_endpoint_gate GREATER share_dispatch)
    message(FATAL_ERROR "windows_invalid_endpoint_must_fail_before_share_dispatch")
endif()
foreach(required IN ITEMS
        "parse_windows_source_endpoint_text"
        "127.0.0.1:8891"
        "端口可选，默认 8888")
    require_text("${source_view_contents}" "${required}"
        "windows_linux_development_source_endpoint_ui_missing")
endforeach()
file(READ "${endpoint_parser_header}" endpoint_parser_header_contents)
require_text("${endpoint_parser_header_contents}" "std::uint16_t defaultPort = 8888"
    "windows_source_default_port_must_remain_8888")
file(READ "${endpoint_parser}" endpoint_parser_contents)
foreach(required IN ITEMS
        "value.front() == '['"
        "value.find(':', firstColon + 1)"
        "port > 65535")
    require_text("${endpoint_parser_contents}" "${required}"
        "windows_source_explicit_port_validation_missing")
endforeach()

message(STATUS "ok: private Windows-Linux development composition is view-only, isolated and opt-in")
