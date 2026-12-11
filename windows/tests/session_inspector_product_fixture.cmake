cmake_minimum_required(VERSION 3.24)

if(NOT DEFINED SUPERCONNECT_WINDOWS_SOURCE_DIR)
    message(FATAL_ERROR "windows_session_inspector_fixture_missing_source")
endif()

set(model "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/presentation/receiver_session_inspector.cpp")
set(model_header "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/presentation/receiver_session_inspector.hpp")
set(layout "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/presentation/receiver_layout.cpp")
set(view "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/win/windows_session_inspector_view.cpp")
set(mailbox "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/win/windows_session_inspector_mailbox.cpp")
set(main "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/win/receiver_main.cpp")
set(product_bootstrap "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/win/windows_product_main.cpp")
set(video "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/win/windows_video_pipeline.cpp")
set(build "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/CMakeLists.txt")

foreach(required_file IN ITEMS
        "${model}" "${model_header}" "${layout}" "${view}" "${mailbox}"
        "${main}" "${product_bootstrap}" "${video}" "${build}")
    if(NOT EXISTS "${required_file}")
        message(FATAL_ERROR "windows_session_inspector_missing_file:${required_file}")
    endif()
endforeach()

file(READ "${model_header}" model_header_source)
file(READ "${model}" model_source)
string(APPEND model_source "\n${model_header_source}")
foreach(required IN ITEMS
        "ReceiverPresentationSnapshot"
        "ScReceiverProgressSnapshotV1"
        "ReceiverSessionInspectorEvidence"
        "ReceiverSessionInspectorCadence"
        "std::chrono::steady_clock"
        "minimumInterval{250}"
        "result.presented = 0"
        "未提供 / 0")
    string(FIND "${model_source}" "${required}" offset)
    if(offset EQUAL -1)
        message(FATAL_ERROR "windows_session_inspector_contract_missing:${required}")
    endif()
endforeach()
foreach(forbidden IN ITEMS "WindowsProductEdition" "supportsInputReturn" "CreateWindowExW(" "Present(")
    string(FIND "${model_source}" "${forbidden}" offset)
    if(NOT offset EQUAL -1)
        message(FATAL_ERROR "windows_session_inspector_model_crossed_boundary:${forbidden}")
    endif()
endforeach()

file(READ "${mailbox}" mailbox_source)
foreach(required IN ITEMS "PostMessageW" "SetTimer" "KillTimer" "Clock::now")
    string(FIND "${mailbox_source}" "${required}" offset)
    if(offset EQUAL -1)
        message(FATAL_ERROR "windows_session_inspector_pacing_missing:${required}")
    endif()
endforeach()

file(READ "${view}" view_source)
foreach(required IN ITEMS
        "theme::surfaceRgb"
        "theme::outlineRgb"
        "当前阶段"
        "自动动作"
        "接收完整"
        "解码提交"
        "解码输出"
        "渲染调用"
        "屏幕呈现")
    string(FIND "${view_source}" "${required}" offset)
    if(offset EQUAL -1)
        message(FATAL_ERROR "windows_session_inspector_view_missing:${required}")
    endif()
endforeach()
foreach(forbidden IN ITEMS "CreateWindowExW(" "Present(" "ReceiverPresentationModel")
    string(FIND "${view_source}" "${forbidden}" offset)
    if(NOT offset EQUAL -1)
        message(FATAL_ERROR "windows_session_inspector_view_owns_runtime:${forbidden}")
    endif()
endforeach()

file(READ "${main}" main_source)
foreach(required IN ITEMS
        "WindowsSessionInspectorMailbox"
        "WM_TIMER"
        "gInspectorMailbox.current()"
        "WM_DPICHANGED"
        "VK_F11")
    string(FIND "${main_source}" "${required}" offset)
    if(offset EQUAL -1)
        message(FATAL_ERROR "windows_session_inspector_host_missing:${required}")
    endif()
endforeach()
file(READ "${product_bootstrap}" product_bootstrap_source)
string(REGEX MATCHALL "CreateWindowExW\\(" windows "${product_bootstrap_source}")
list(LENGTH windows window_count)
if(NOT window_count EQUAL 1)
    message(FATAL_ERROR "windows_session_inspector_must_share_single_window:${window_count}")
endif()

file(READ "${video}" video_source)
string(FIND "${video_source}" "progress_.observation_ended" ended_offset)
string(FIND "${video_source}" "progress_.presented" fake_presented_offset)
string(FIND "${video_source}" "onInspectorSnapshot_(session, *snapshot)" observer_offset)
if(ended_offset EQUAL -1 OR NOT fake_presented_offset EQUAL -1
   OR observer_offset EQUAL -1)
    message(FATAL_ERROR "windows_session_inspector_requires_unobservable_scanout_boundary")
endif()

file(READ "${build}" build_source)
foreach(required IN ITEMS
        "src/win/windows_session_inspector_mailbox.cpp"
        "src/win/windows_session_inspector_view.cpp"
        "superconnect_windows_receiver_baseline"
        "add_superconnect_windows_product(superconnect_windows_standard")
    string(FIND "${build_source}" "${required}" offset)
    if(offset EQUAL -1)
        message(FATAL_ERROR "windows_session_inspector_product_graph_missing:${required}")
    endif()
endforeach()

foreach(module IN ITEMS
        "${model}" "${layout}" "${view}" "${mailbox}" "${main}" "${product_bootstrap}")
    file(STRINGS "${module}" module_lines)
    list(LENGTH module_lines module_line_count)
    if(module_line_count GREATER 500)
        message(FATAL_ERROR "windows_session_inspector_module_over_500:${module}:${module_line_count}")
    endif()
endforeach()

message(STATUS "ok: Windows Standard uses one warm typed session inspector at <=4 Hz")
