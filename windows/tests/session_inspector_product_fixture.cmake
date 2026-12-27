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
set(runtime "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/win/windows_receiver_runtime.cpp")
set(mirror "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/win/windows_mirror_window.cpp")
set(receiver_view "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/win/windows_receiver_view.cpp")
set(product_bootstrap "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/win/windows_product_main.cpp")
set(video "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/src/win/windows_video_pipeline.cpp")
set(build "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/CMakeLists.txt")

foreach(required_file IN ITEMS
        "${model}" "${model_header}" "${layout}" "${view}" "${mailbox}"
        "${main}" "${runtime}" "${mirror}" "${receiver_view}" "${product_bootstrap}" "${video}" "${build}")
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

# The main window owns the mailbox. Its render target is the mirror, where
# timer/wake messages, keyboard shortcuts and opt-in painting are consumed.
function(require_inspector_host owner)
    file(READ "${owner}" contents)
    string(REGEX REPLACE "[ \t\r\n]+" " " contents "${contents}")
    foreach(required IN LISTS ARGN)
        string(FIND "${contents}" "${required}" offset)
        if(offset EQUAL -1)
            message(FATAL_ERROR "windows_session_inspector_host_missing:${owner}:${required}")
        endif()
    endforeach()
endfunction()
require_inspector_host("${main}"
    "WindowsSessionInspectorMailbox gInspectorMailbox"
    "gMirror.window_owner(), gWindow, gInspectorMailbox,"
    "gInspectorMailbox.clear(gMirror.hwnd())"
    "WM_DPICHANGED")
require_inspector_host("${runtime}"
    "auto* renderWindowValue = &context.renderWindow"
    "auto* inspectorMailbox = &context.inspectorMailbox"
    "inspectorMailbox->post(renderWindowValue->load(), sessionGeneration, snapshot)")
require_inspector_host("${mirror}"
    "case WindowsSessionInspectorMailbox::wakeMessage: if(r.inspectorMailbox.drain(window_)) refresh()"
    "case WM_TIMER: if(wp==WindowsSessionInspectorMailbox::timerId && r.inspectorMailbox.drain(window_)) refresh()"
    "case WM_DPICHANGED:"
    "if(wp==VK_F11) { fullscreen(false)"
    "if(wp==VK_F12) { view_.toggle_diagnostics()"
    "view_.paint(window_,dc,bounds,r.presentation->snapshot(),r.inspectorMailbox.current()")
require_inspector_host("${receiver_view}"
    "if (diagnosticsVisible_) inspector_.paint("
    "receiver_session_inspector_snapshot(snapshot, inspectorEvidence)")
foreach(owner IN ITEMS "${product_bootstrap}" "${mirror}")
    file(READ "${owner}" window_source)
    string(REGEX MATCHALL "CreateWindowExW\\(" windows "${window_source}")
    list(LENGTH windows window_count)
    if(NOT window_count EQUAL 1)
        message(FATAL_ERROR "windows_session_inspector_must_share_single_window:${owner}:${window_count}")
    endif()
endforeach()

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
        "src/presentation/receiver_session_inspector.cpp"
        "src/win/windows_receiver_runtime.cpp"
        "src/win/windows_mirror_window.cpp"
        "src/win/windows_receiver_view.cpp"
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
        "${model}" "${layout}" "${view}" "${mailbox}"
        "${main}" "${runtime}" "${mirror}" "${receiver_view}" "${product_bootstrap}")
    file(STRINGS "${module}" module_lines ENCODING UTF-8)
    list(LENGTH module_lines module_line_count)
    if(module_line_count GREATER 500)
        message(FATAL_ERROR "windows_session_inspector_module_over_500:${module}:${module_line_count}")
    endif()
endforeach()

message(STATUS "ok: Windows Standard uses a typed session inspector in the mirror at <=4 Hz")
