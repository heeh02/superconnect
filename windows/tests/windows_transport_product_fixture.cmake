cmake_minimum_required(VERSION 3.24)

if(NOT DEFINED SUPERCONNECT_WINDOWS_SOURCE_DIR)
    message(FATAL_ERROR "windows_transport_product_fixture_missing_source")
endif()

set(source_dir "${SUPERCONNECT_WINDOWS_SOURCE_DIR}")
set(cmake_source "${source_dir}/CMakeLists.txt")
set(source_transport "${source_dir}/src/win/windows_source_transport.cpp")
set(source_transport_header "${source_dir}/src/win/windows_source_transport.hpp")
set(source_transport_tests "${source_dir}/tests/windows_source_transport_tests.cpp")
set(transport_endpoint "${source_dir}/src/win/windows_transport_endpoint.cpp")
set(name_lookup "${source_dir}/src/win/windows_name_lookup.hpp")
set(transport_endpoint_header "${source_dir}/src/win/windows_transport_endpoint.hpp")
set(receiver_server_header "${source_dir}/src/win/windows_receiver_server.hpp")
set(receiver_server "${source_dir}/src/win/windows_receiver_server.cpp")
set(receiver_listener "${source_dir}/src/win/windows_receiver_listener.cpp")
set(receiver_writer "${source_dir}/src/win/windows_receiver_writer.cpp")
set(receiver_control "${source_dir}/src/win/windows_receiver_control.cpp")
set(receiver_admission "${source_dir}/src/win/windows_receiver_admission.cpp")
foreach(required_file IN ITEMS
        "${cmake_source}" "${source_transport}"
        "${source_transport_header}" "${source_transport_tests}"
        "${transport_endpoint}"
        "${transport_endpoint_header}" "${receiver_server_header}"
        "${receiver_server}" "${receiver_listener}"
        "${receiver_writer}" "${receiver_control}"
        "${receiver_admission}")
    if(NOT EXISTS "${required_file}")
        message(FATAL_ERROR "windows_transport_product_missing_file:${required_file}")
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
        "../transport/Cargo.toml"
        "../transport/Cargo.lock"
        "superconnect_transport.lib"
        "superconnect_transport"
        "superconnect_windows_receiver_baseline"
        "superconnect_windows_source_native"
        "superconnect_windows_transport_adapter"
        "release/libsuperconnect_transport.a")
    require_text("${cmake_contents}" "${required}"
        "windows_transport_cmake_link_missing")
endforeach()
file(READ "${source_transport}" source_contents)
foreach(required IN ITEMS
        "sc_transport_api_version_v1"
        "sc_transport_connect_v1"
        "sc_transport_cancel_new_v1"
        "sc_transport_cancel_v1"
        "sc_transport_cancel_free_v1"
        "sc_transport_stream_read_v1"
        "sc_transport_writer_new_v1"
        "sc_transport_writer_submit_v1"
        "sc_transport_writer_poll_v1"
        "sc_transport_writer_shutdown_v1"
        "sc_transport_writer_free_v1"
        "sc_transport_stream_shutdown_v1"
        "sc_transport_stream_free_v1"
        "windows_resolve_transport_endpoints"
        "SC_TRANSPORT_STREAM_BLOCKING | SC_TRANSPORT_STREAM_NODELAY"
        "kMaximumQueuedWrites = 64"
        "kMaximumQueuedBytes = 1U << 20")
    require_text("${source_contents}" "${required}"
        "windows_source_rust_transport_adoption_missing")
endforeach()
foreach(forbidden IN ITEMS "std::deque<Outbound>" "send(" "recv(" "SOCKET")
    forbid_text("${source_contents}" "${forbidden}"
        "windows_source_retains_duplicate_socket_or_writer")
endforeach()
file(READ "${source_transport_header}" source_header_contents)
require_text("${source_header_contents}" "Rust owns the bounded asynchronous writer"
    "windows_source_single_writer_ownership_unstated")
file(READ "${source_transport_tests}" source_transport_test_contents)
foreach(required IN ITEMS
        "sc_transport_listener_new_v1"
        "WindowsSourceTransport"
        "writeCompleted"
        "stop_and_require_idle_read_drain"
        "wait_for_payload(identity, peerPayload)"
        "secondPayload == payload(0x72, 12'347)"
        "second generation receives no stale identity callback")
    require_text("${source_transport_test_contents}" "${required}"
        "windows_source_transport_loopback_test_missing")
endforeach()
foreach(forbidden IN ITEMS "CngSourceAuthenticator" "CngReceiverAuthenticator"
        "SC-LICENSE" "windows_commercial")
    forbid_text("${source_transport_test_contents}" "${forbidden}"
        "windows_source_transport_loopback_test_must_not_use_product_credentials")
endforeach()
require_text("${cmake_contents}"
    "add_executable(superconnect_windows_source_transport_tests"
    "windows_source_transport_loopback_test_not_registered")
require_text("${cmake_contents}"
    "add_test(NAME superconnect_windows_source_transport_tests"
    "windows_source_transport_loopback_test_not_registered")
file(READ "${transport_endpoint}" endpoint_adapter_contents)
file(READ "${name_lookup}" lookup_contents)
foreach(required IN ITEMS "GetAddrInfoExW" "GetAddrInfoExCancel" "FreeAddrInfoExW")
    require_text("${lookup_contents}" "${required}" "windows_source_async_name_lookup_missing")
endforeach()
require_text("${cmake_contents}" "tests/windows_name_lookup_tests.cpp"
    "windows_source_name_lookup_tests_not_registered")
require_text("${source_transport_test_contents}" "run_windows_name_lookup_tests();"
    "windows_source_name_lookup_tests_not_invoked")
require_text("${source_contents}" "requested.host, requested.port, token, deadline"
    "windows_source_lookup_missing_connector_deadline")
forbid_text("${endpoint_adapter_contents}" "getaddrinfo("
    "windows_source_retains_blocking_dns")
foreach(required IN ITEMS "numeric_endpoint(" "AF_INET" "AF_INET6"
        "api.begin(" "api.cancel(" ".wait_until(lock, stop, deadline")
    require_text("${endpoint_adapter_contents}" "${required}"
        "windows_source_numeric_endpoint_resolution_missing")
endforeach()
file(READ "${transport_endpoint_header}" endpoint_adapter_header_contents)
require_text("${endpoint_adapter_header_contents}" "windows_transport_listener_endpoint"
    "windows_receiver_numeric_bind_adapter_missing")

file(READ "${receiver_server_header}" receiver_header_contents)
require_text("${receiver_header_contents}" "std::deque<Outbound>"
    "windows_receiver_scheduler_must_remain_single_native_owner")
require_text("${receiver_header_contents}" "kHardQueueByteLimit"
    "windows_receiver_outbound_queue_must_bound_aggregate_bytes")
require_text("${receiver_header_contents}" "ScTransportStreamHandleV1*> clientStream_"
    "windows_receiver_stream_handle_not_owned")
foreach(file IN ITEMS "${receiver_server}" "${receiver_listener}"
        "${receiver_writer}" "${receiver_control}"
        "${receiver_admission}")
    file(READ "${file}" receiver_contents)
    foreach(forbidden IN ITEMS "SOCKET" "recv(" "send(" "accept(" "bind(" "closesocket(")
        forbid_text("${receiver_contents}" "${forbidden}"
            "windows_receiver_retains_winsock_effect")
    endforeach()
endforeach()
file(READ "${receiver_listener}" listener_contents)
foreach(required IN ITEMS
        "sc_transport_listener_new_v1"
        "sc_transport_listener_accept_v1"
        "sc_transport_listener_free_v1"
        "sc_transport_cancel_new_v1"
        "sc_transport_cancel_v1"
        "sc_transport_cancel_free_v1"
        "SC_TRANSPORT_STREAM_BLOCKING | SC_TRANSPORT_STREAM_NODELAY"
        "options.read_timeout_ms = 1'000")
    require_text("${listener_contents}" "${required}"
        "windows_receiver_listener_transport_contract_missing")
endforeach()
file(READ "${receiver_server}" receiver_session_contents)
foreach(required IN ITEMS
        "sc_transport_stream_read_v1"
        "SC_TRANSPORT_TIMEOUT"
        "session->ingest")
    require_text("${receiver_session_contents}" "${required}"
        "windows_receiver_session_read_adapter_missing")
endforeach()
file(READ "${receiver_writer}" receiver_writer_contents)
require_text("${receiver_writer_contents}" "sc_transport_stream_write_all_v1"
    "windows_receiver_write_through_missing")
forbid_text("${receiver_writer_contents}" "sc_transport_writer_new_v1"
    "windows_receiver_must_not_stack_a_second_writer_queue")

message(STATUS "ok: Windows Source and Receiver use the shared transport ABI with one bounded scheduler each")
