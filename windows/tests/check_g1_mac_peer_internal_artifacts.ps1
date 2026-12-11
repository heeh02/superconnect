param(
    [Parameter(Mandatory = $true)] [string]$InternalExe,
    [Parameter(Mandatory = $true)] [string]$InternalMap,
    [Parameter(Mandatory = $true)] [string]$StandardExe,
    [Parameter(Mandatory = $true)] [string]$StandardMap
)

$ErrorActionPreference = "Stop"
Set-StrictMode -Version Latest

function Fail-Gate([string]$Message) {
    throw "windows_g1_mac_peer_internal_artifact_gate: $Message"
}

function Require-File([string]$Path) {
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        Fail-Gate "artifact missing: $Path"
    }
}

function Dumpbin-Text([string]$Mode, [string]$Path) {
    $command = Get-Command dumpbin.exe -ErrorAction SilentlyContinue
    if ($null -eq $command) { Fail-Gate "dumpbin.exe is unavailable" }
    $text = & $command.Source /nologo $Mode $Path 2>&1 | Out-String
    if ($LASTEXITCODE -ne 0) { Fail-Gate "dumpbin $Mode failed for $Path`n$text" }
    return $text
}

function Require-Match([string]$Text, [string]$Pattern, [string]$Message) {
    if ($Text -notmatch $Pattern) { Fail-Gate $Message }
}

function Forbid-Match([string]$Text, [string]$Pattern, [string]$Message) {
    if ($Text -match $Pattern) { Fail-Gate $Message }
}

foreach ($path in @($InternalExe, $InternalMap, $StandardExe, $StandardMap)) {
    Require-File $path
}
if ([IO.Path]::GetFileName($InternalExe) -cne "superconnect-g1-mac-peer-internal.exe") {
    Fail-Gate "internal executable filename is not exact"
}
if ([IO.Path]::GetFileName($StandardExe) -cne "superconnect.exe") {
    Fail-Gate "Standard executable filename changed"
}

$internalVersion = [Diagnostics.FileVersionInfo]::GetVersionInfo((Resolve-Path $InternalExe))
if ($internalVersion.ProductName -cne "Superconnect G1 Mac Peer Internal" -or
    $internalVersion.InternalName -cne "superconnect-g1-mac-peer-internal" -or
    $internalVersion.OriginalFilename -cne "superconnect-g1-mac-peer-internal.exe" -or
    $internalVersion.FileDescription -cne "Superconnect G1 Mac Peer Internal Test") {
    Fail-Gate "internal PE identity is not visibly isolated"
}
$standardVersion = [Diagnostics.FileVersionInfo]::GetVersionInfo((Resolve-Path $StandardExe))
if ($standardVersion.ProductName -cne "Superconnect" -or
    $standardVersion.InternalName -cne "superconnect" -or
    $standardVersion.OriginalFilename -cne "superconnect.exe") {
    Fail-Gate "Standard PE identity changed"
}
if ((Get-AuthenticodeSignature -FilePath $InternalExe).Status -ne "NotSigned") {
    Fail-Gate "private development internal artifact must remain unsigned"
}

$internalExports = Dumpbin-Text "/exports" $InternalExe
$standardExports = Dumpbin-Text "/exports" $StandardExe
foreach ($symbol in @(
    "sc_windows_product_composition_api_v1",
    "sc_windows_g1_mac_peer_internal_composition_v1",
    "sc_core_abi_version_v1",
    "sc_auth_proof_verify_v1",
    "sc_secure_connection_new_v1",
    "sc_secure_connection_seal_frame_v1",
    "sc_secure_connection_push_v1"
)) {
    Require-Match $internalExports ("\b{0}\b" -f [regex]::Escape($symbol)) `
        "internal artifact is missing $symbol"
}
Forbid-Match $internalExports "\bsc_windows_standard_composition_v1\b" `
    "internal artifact exports the Standard physical marker"
Require-Match $standardExports "\bsc_windows_standard_composition_v1\b" `
    "Standard artifact lost its physical marker"
Forbid-Match $standardExports "\bsc_windows_g1_mac_peer_internal_composition_v1\b" `
    "Standard artifact exports the internal physical marker"

$internalMapText = Get-Content -LiteralPath $InternalMap -Raw
$standardMapText = Get-Content -LiteralPath $StandardMap -Raw
Require-Match $internalMapText "g1_mac_peer_internal_composition" `
    "internal link map lacks its composition owner"
Forbid-Match $standardMapText "g1_mac_peer_internal_composition" `
    "Standard link map contains the internal composition owner"

Write-Output ("INTERNAL_SHA256={0}" -f `
    (Get-FileHash -LiteralPath $InternalExe -Algorithm SHA256).Hash.ToLowerInvariant())
Write-Output ("STANDARD_SHA256={0}" -f `
    (Get-FileHash -LiteralPath $StandardExe -Algorithm SHA256).Hash.ToLowerInvariant())
Write-Output "PASS: internal and Standard Windows PE identities are separated"
