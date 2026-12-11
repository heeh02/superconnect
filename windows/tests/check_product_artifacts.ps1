param(
    [Parameter(Mandatory = $true)] [string]$StandardExe,
    [Parameter(Mandatory = $true)] [string]$StandardMap,
    [string]$ExpectedSignerThumbprint = "",
    [string]$VersionHeader = "",
    [string]$CoreSymbolsFile = "",
    [switch]$RemovedCodeEvidenceOnly,
    [string]$EvidenceOnlyFixtureContract = ""
)

$ErrorActionPreference = "Stop"
Set-StrictMode -Version Latest

function Fail-Gate([string]$Message) { throw "windows_product_artifact_gate: $Message" }
function Require-Match([string]$Text, [string]$Pattern, [string]$Message) {
    if ($Text -notmatch $Pattern) { Fail-Gate $Message }
}
function Forbid-Match([string]$Text, [string]$Pattern, [string]$Message) {
    if ($Text -match $Pattern) { Fail-Gate $Message }
}

function Find-Dumpbin {
    $command = Get-Command dumpbin.exe -ErrorAction SilentlyContinue
    if ($null -ne $command) { return $command.Source }
    $vswhere = Join-Path ${env:ProgramFiles(x86)} "Microsoft Visual Studio\Installer\vswhere.exe"
    if (-not (Test-Path -LiteralPath $vswhere)) { Fail-Gate "vswhere.exe is unavailable" }
    $installation = & $vswhere -latest -products * `
        -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 `
        -property installationPath | Select-Object -First 1
    if ([string]::IsNullOrWhiteSpace($installation)) {
        Fail-Gate "Visual Studio C++ tools are unavailable"
    }
    $toolsRoot = Join-Path $installation "VC\Tools\MSVC"
    if (-not (Test-Path -LiteralPath $toolsRoot -PathType Container)) {
        Fail-Gate "Visual Studio MSVC tool directory is unavailable"
    }
    $versionDirectories = @(Get-ChildItem -LiteralPath $toolsRoot -Directory |
        Where-Object { $_.Name -match '^[0-9]+\.[0-9]+\.[0-9]+(?:\.[0-9]+)?$' } |
        Sort-Object { [version]$_.Name } -Descending)
    foreach ($directory in $versionDirectories) {
        $candidate = Join-Path $directory.FullName "bin\Hostx64\x64\dumpbin.exe"
        if (Test-Path -LiteralPath $candidate -PathType Leaf) { return $candidate }
    }
    Fail-Gate "dumpbin.exe was not found"
}

function Find-SignTool {
    $command = Get-Command signtool.exe -ErrorAction SilentlyContinue
    if ($null -ne $command) { return $command.Source }
    $kitsRoot = Join-Path ${env:ProgramFiles(x86)} "Windows Kits\10\bin"
    if (-not (Test-Path -LiteralPath $kitsRoot -PathType Container)) {
        Fail-Gate "Windows SDK bin directory is unavailable"
    }
    $versionDirectories = @(Get-ChildItem -LiteralPath $kitsRoot -Directory |
        Where-Object { $_.Name -match '^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$' } |
        Sort-Object { [version]$_.Name } -Descending)
    foreach ($directory in $versionDirectories) {
        $candidate = Join-Path $directory.FullName "x64\signtool.exe"
        if (Test-Path -LiteralPath $candidate -PathType Leaf) { return $candidate }
    }
    $legacy = Join-Path $kitsRoot "x64\signtool.exe"
    if (Test-Path -LiteralPath $legacy -PathType Leaf) { return $legacy }
    Fail-Gate "signtool.exe was not found"
}

function Read-Release-Version([string]$Path) {
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        Fail-Gate "shared release version header missing: $Path"
    }
    $contents = Get-Content -LiteralPath $Path -Raw
    $versionMatch = [regex]::Match($contents,
        '(?m)^#define\s+SC_WINDOWS_RELEASE_VERSION\s+"([0-9]+\.[0-9]+\.[0-9]+)"\s*$')
    $buildMatch = [regex]::Match($contents,
        '(?m)^#define\s+SC_WINDOWS_RELEASE_BUILD\s+"([1-9][0-9]*)"\s*$')
    if (-not $versionMatch.Success -or -not $buildMatch.Success) {
        Fail-Gate "shared release version header is malformed"
    }
    return [PSCustomObject]@{
        Version = $versionMatch.Groups[1].Value
        Build = $buildMatch.Groups[1].Value
    }
}

function Read-Core-Symbols([string]$Path) {
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        Fail-Gate "release core symbol contract missing: $Path"
    }
    $symbols = @(Get-Content -LiteralPath $Path)
    $unique = [System.Collections.Generic.HashSet[string]]::new(
        [StringComparer]::Ordinal)
    foreach ($symbol in $symbols) {
        if ([string]::IsNullOrWhiteSpace($symbol) -or
            $symbol -cnotmatch '^sc_[a-z0-9_]+$') {
            Fail-Gate "release core symbol contract contains an invalid symbol"
        }
        if (-not $unique.Add($symbol)) {
            Fail-Gate "release core symbol contract contains a duplicate symbol"
        }
    }
    if ($symbols.Count -eq 0) {
        Fail-Gate "release core symbol contract is empty"
    }
    return $symbols
}

function Read-Dumpbin-ExportNames([string]$Text) {
    $names = [System.Collections.Generic.HashSet[string]]::new(
        [StringComparer]::Ordinal)
    foreach ($line in ($Text -split "`r?`n")) {
        $match = [regex]::Match($line,
            '^\s*\d+\s+[0-9A-Fa-f]+\s+[0-9A-Fa-f]+\s+(?<name>sc_[a-z0-9_]+)\s*$')
        if (-not $match.Success) { continue }
        if (-not $names.Add($match.Groups["name"].Value)) {
            Fail-Gate "final PE export table contains a duplicate canonical symbol"
        }
    }
    return ,$names
}

function Dumpbin-Text([string]$Dumpbin, [string]$Mode, [string]$Path) {
    $text = & $Dumpbin /nologo $Mode $Path 2>&1 | Out-String
    if ($LASTEXITCODE -ne 0) { Fail-Gate "dumpbin $Mode failed for $Path`n$text" }
    return $text
}

function Get-Digest([string]$Path) {
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        Fail-Gate "artifact missing: $Path"
    }
    return (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant()
}

function Require-Unchanged([string]$Path, [string]$Before) {
    if ((Get-Digest $Path) -cne $Before) {
        Fail-Gate "artifact changed during final inspection: $Path"
    }
}

function Check-Identity([string]$Path, [object]$ReleaseVersion) {
    if ([IO.Path]::GetFileName($Path) -cne "superconnect.exe") {
        Fail-Gate "Standard executable must be named superconnect.exe"
    }
    $version = [Diagnostics.FileVersionInfo]::GetVersionInfo((Resolve-Path $Path))
    if ($version.ProductName -cne "Superconnect" -or
        $version.InternalName -cne "superconnect" -or
        $version.OriginalFilename -cne "superconnect.exe" -or
        $version.ProductVersion -cne $ReleaseVersion.Version -or
        $version.FileVersion -cne "$($ReleaseVersion.Version).$($ReleaseVersion.Build)") {
        Fail-Gate "Standard executable identity/version is not exact"
    }
}

$removedCode = . (Join-Path $PSScriptRoot "removed_code_map_evidence.ps1") `
    -TokenDirectory $PSScriptRoot -StandardMap $StandardMap `
    -FixtureOnly:$($RemovedCodeEvidenceOnly.IsPresent) `
    -FixtureContract $EvidenceOnlyFixtureContract
if ($RemovedCodeEvidenceOnly.IsPresent) {
    Write-Output "PASS: removed-code link-map fixture evidence"
    exit 0
}
if (-not [string]::IsNullOrWhiteSpace($EvidenceOnlyFixtureContract)) {
    Fail-Gate "fixture contract is invalid in the production artifact path"
}

if ([string]::IsNullOrWhiteSpace($VersionHeader)) {
    $VersionHeader = Join-Path $PSScriptRoot "..\src\product\release_version.rc.h"
}
if ([string]::IsNullOrWhiteSpace($CoreSymbolsFile)) {
    $CoreSymbolsFile = Join-Path $PSScriptRoot "..\release_core_symbols.txt"
}
$releaseVersion = Read-Release-Version $VersionHeader
$releaseCoreSymbols = @(Read-Core-Symbols $CoreSymbolsFile)
$standardMapSnapshot = $removedCode.Standard
$exeBefore = Get-Digest $StandardExe
Check-Identity $StandardExe $releaseVersion

$dumpbin = Find-Dumpbin
$exports = Dumpbin-Text $dumpbin "/exports" $StandardExe
$dependencies = Dumpbin-Text $dumpbin "/dependents" $StandardExe
$symbols = Dumpbin-Text $dumpbin "/symbols" $StandardExe
$binaryEvidence = "$exports`n$symbols"
$exportNames = Read-Dumpbin-ExportNames $exports

foreach ($required in @(
    "sc_windows_product_composition_api_v1",
    "sc_windows_standard_composition_v1",
    "sc_windows_input_ownership_active_marker_v1",
    "sc_windows_listener_lifecycle_active_marker_v1",
    "sc_windows_receiver_progress_active_marker_v1",
    "sc_windows_receiver_presentation_active_marker_v1",
    "sc_windows_capability_intent_v2_active_marker_v2",
    "sc_windows_core_abi_active_marker_v1"
)) {
    Require-Match $exports ("(?im)\b" + [regex]::Escape($required) + "\b") `
        "Standard export missing: $required"
}
Forbid-Match $exports "(?im)sc_windows_(free|vip|private|udp|relay|dev_unlock)" `
    "Standard exports a retired tier/private marker"
Require-Match $dependencies "(?im)\bWS2_32\.dll\b" "WinSock receiver dependency missing"
Forbid-Match $dependencies "(?im)superconnect_core\.dll" `
    "Rust core must remain a static fail-closed dependency"
Forbid-Match $dependencies "(?im)superconnect.*(private|udp|relay|dev).*\.dll" `
    "unapproved private/development dependency present"
Forbid-Match $binaryEvidence "(?im)\bsc_core_test_panic_v1\b" `
    "final EXE contains test-only Rust symbol sc_core_test_panic_v1"
foreach ($symbol in $releaseCoreSymbols) {
    if (-not $exportNames.Contains($symbol)) {
        Fail-Gate "final PE export table omits active Rust symbol $symbol"
    }
}
Assert-Removed-Code-Absent @($binaryEvidence) @($removedCode.Symbols)

if (-not [string]::IsNullOrWhiteSpace($ExpectedSignerThumbprint)) {
    if ([System.Environment]::OSVersion.Platform -ne [System.PlatformID]::Win32NT) {
        Fail-Gate "Authenticode verification requires a real Windows host"
    }
    $expected = ($ExpectedSignerThumbprint -replace '\s', '').ToUpperInvariant()
    if ($expected -notmatch '^[0-9A-F]{40}$') {
        Fail-Gate "ExpectedSignerThumbprint must be a 40-character certificate thumbprint"
    }
    $signTool = Find-SignTool
    $verifyText = & $signTool verify /pa /all /v $StandardExe 2>&1 | Out-String
    if ($LASTEXITCODE -ne 0) {
        Fail-Gate "signtool Authenticode verification failed`n$verifyText"
    }
    $signature = Get-AuthenticodeSignature -LiteralPath $StandardExe
    if ($signature.Status -ne [System.Management.Automation.SignatureStatus]::Valid -or
        $null -eq $signature.SignerCertificate -or
        $signature.SignerCertificate.Thumbprint.ToUpperInvariant() -cne $expected) {
        Fail-Gate "Standard Authenticode signer/status mismatch"
    }
}

Require-Unchanged $StandardExe $exeBefore
Require-Unchanged $StandardMap $standardMapSnapshot.Sha256
Write-Output "PASS: Windows Standard final executable identity, exports, dependencies, and signature"
