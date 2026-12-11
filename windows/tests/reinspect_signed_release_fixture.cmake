cmake_minimum_required(VERSION 3.24)

if(NOT DEFINED SUPERCONNECT_WINDOWS_SOURCE_DIR)
    message(FATAL_ERROR "windows_signed_reinspection_fixture_missing_source")
endif()

set(entry "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/reinspect-signed-release.ps1")
foreach(required IN ITEMS
        "${entry}"
        "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/build-store-msix.ps1"
        "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/tests/check_product_artifacts.ps1"
        "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/../tools/windows_release_receipt.py"
        "${SUPERCONNECT_WINDOWS_SOURCE_DIR}/../tools/windows_release_manifest_v3.py")
    if(NOT EXISTS "${required}")
        message(FATAL_ERROR "windows_signed_reinspection_fixture_missing:${required}")
    endif()
endforeach()

file(READ "${entry}" source)

function(require_text token)
    string(FIND "${source}" "${token}" offset)
    if(offset EQUAL -1)
        message(FATAL_ERROR "windows_signed_reinspection_missing:${token}")
    endif()
endfunction()

function(forbid_text token)
    string(FIND "${source}" "${token}" offset)
    if(NOT offset EQUAL -1)
        message(FATAL_ERROR "windows_signed_reinspection_unsafe:${token}")
    endif()
endfunction()

foreach(token IN ITEMS
        "[System.PlatformID]::Win32NT"
        "signed artifact reinspection requires a real Windows host"
        "CN=Superconnect Windows CI Authenticode Gate"
        "Reject-TestOnlyCiIdentity"
        "test-only CI Authenticode identity is forbidden"
        "self-signed Authenticode identity is forbidden"
        "$Certificate.Subject -ceq $Certificate.Issuer"
        "^[0-9a-f]{40}$"
        "[System.Management.Automation.SignatureStatus]::Valid"
        "TimeStamperCertificate"
        "tests\\check_product_artifacts.ps1"
        "build-store-msix.ps1"
        "windows_release_receipt.py"
        "windows_release_manifest_v3.py"
        "--require-timestamp"
        "makeappx.exe"
        "signtool.exe"
        "check_core_abi_observer_products.ps1"
        "MSIX does not contain the inspected Standard EXE")
    require_text("${token}")
endforeach()

foreach(token IN ITEMS
        "New-SelfSignedCertificate"
        "Cert:\\CurrentUser\\Root"
        "Superconnect.Standard.CI"
        "CI Authenticode fixture")
    forbid_text("${token}")
endforeach()

# The known CI subject must lead to a hard Fail-Gate path. This fixture runs on non-Windows hosts
# without invoking PowerShell, signing tools, package tools, or a fabricated evidence bundle.
string(FIND "${source}" "if ($Certificate.Subject -ceq $TestOnlyCiSubject)" subject_offset)
string(FIND "${source}" "Fail-Gate \"test-only CI Authenticode identity is forbidden\"" fail_offset)
string(FIND "${source}" "if ($Certificate.Subject -ceq $Certificate.Issuer)" self_signed_offset)
string(FIND "${source}" "Fail-Gate \"self-signed Authenticode identity is forbidden\"" self_signed_fail_offset)
string(FIND "${source}" "Reject-TestOnlyCiIdentity $signature.SignerCertificate" reject_offset)
string(FIND "${source}" "[System.Management.Automation.SignatureStatus]::Valid" valid_offset)
if(subject_offset EQUAL -1 OR fail_offset EQUAL -1 OR self_signed_offset EQUAL -1 OR
        self_signed_fail_offset EQUAL -1 OR reject_offset EQUAL -1 OR valid_offset EQUAL -1 OR
        fail_offset LESS subject_offset OR self_signed_fail_offset LESS self_signed_offset OR
        valid_offset LESS reject_offset)
    message(FATAL_ERROR "windows_signed_reinspection_ci_identity_can_pass")
endif()

message(STATUS "ok: Windows signed reinspection rejects CI self-signing and requires real inputs")
