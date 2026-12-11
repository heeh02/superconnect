# release_core_symbols.txt is the sole source of the release export surface. Every consumer derives
# its list and count from this parser; no product, artifact or fixture carries a mirrored count.
function(superconnect_read_release_core_symbols contract_file out_symbols out_count)
    if(NOT EXISTS "${contract_file}" OR IS_DIRECTORY "${contract_file}")
        message(FATAL_ERROR "windows_release_core_symbol_contract_missing")
    endif()

    file(READ "${contract_file}" contract_contents)
    string(REPLACE "\r\n" "\n" contract_contents "${contract_contents}")
    string(REPLACE "\r" "\n" contract_contents "${contract_contents}")
    if(contract_contents MATCHES "^\n"
       OR contract_contents MATCHES "\n\n"
       OR contract_contents MATCHES "\n[ \t]+\n")
        message(FATAL_ERROR "windows_release_core_symbol_contract_blank_line")
    endif()

    file(STRINGS "${contract_file}" parsed_symbols)
    set(unique_symbols)
    foreach(symbol IN LISTS parsed_symbols)
        string(STRIP "${symbol}" stripped_symbol)
        if(NOT stripped_symbol STREQUAL symbol
           OR NOT symbol MATCHES "^sc_[a-z0-9_]+$")
            message(FATAL_ERROR "windows_release_core_symbol_contract_invalid")
        endif()
        list(FIND unique_symbols "${symbol}" duplicate_index)
        if(NOT duplicate_index EQUAL -1)
            message(FATAL_ERROR "windows_release_core_symbol_contract_duplicate")
        endif()
        list(APPEND unique_symbols "${symbol}")
    endforeach()

    list(LENGTH unique_symbols symbol_count)
    if(symbol_count LESS 1)
        message(FATAL_ERROR "windows_release_core_symbol_contract_empty")
    endif()
    set(${out_symbols} "${unique_symbols}" PARENT_SCOPE)
    set(${out_count} "${symbol_count}" PARENT_SCOPE)
endfunction()

function(superconnect_export_release_core_symbols target contract_file)
    if(NOT MSVC)
        message(FATAL_ERROR "windows_release_core_symbols_require_msvc")
    endif()
    superconnect_read_release_core_symbols(
        "${contract_file}" release_core_symbols release_core_symbol_count)
    set_property(TARGET ${target} PROPERTY
        SUPERCONNECT_RELEASE_CORE_SYMBOL_COUNT "${release_core_symbol_count}")
    set_property(TARGET ${target} APPEND PROPERTY LINK_DEPENDS "${contract_file}")
    foreach(symbol IN LISTS release_core_symbols)
        target_link_options(${target} PRIVATE "/EXPORT:${symbol}")
    endforeach()
endfunction()
