# Toolchain authority: release/TOOLCHAINS.lock.json
param(
    [Parameter(Mandatory = $true)] [string]$StandardExe,
    [Parameter(Mandatory = $true)] [string]$StandardMap,
    [Parameter(Mandatory = $true)] [string]$Msix,
    [Parameter(Mandatory = $true)] [string]$InspectionReceipt,
    [Parameter(Mandatory = $true)] [string]$PackageName,
    [Parameter(Mandatory = $true)] [string]$Publisher,
    [Parameter(Mandatory = $true)] [string]$ExpectedSignerThumbprint,
    [Parameter(Mandatory = $true)] [string]$ExpectedCertificateSha256,
    [Parameter(Mandatory = $true)] [string]$SourceGitSha,
    [ValidateSet("x64", "arm64")] [string]$Architecture = "x64"
)

$ErrorActionPreference = "Stop"
Set-StrictMode -Version Latest

$TestOnlyCiSubject = "CN=Superconnect Windows CI Authenticode Gate"

function Fail-Gate([string]$Message) { throw "windows_signed_reinspection: $Message" }

function Require-File([string]$Path, [string]$Label) {
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf) -or
        ((Get-Item -LiteralPath $Path).Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        Fail-Gate "$Label must be a regular non-symlink file"
    }
}

function Get-Sha256([string]$Path) {
    return (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant()
}

function Certificate-Sha256(
    [System.Security.Cryptography.X509Certificates.X509Certificate2]$Certificate
) {
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try { $bytes = $sha.ComputeHash($Certificate.RawData) } finally { $sha.Dispose() }
    return (($bytes | ForEach-Object { $_.ToString("x2") }) -join '')
}

function Find-SdkTool([string]$Name) {
    $command = Get-Command $Name -ErrorAction SilentlyContinue
    if ($null -ne $command) { return $command.Source }
    $kitsRoot = Join-Path ${env:ProgramFiles(x86)} "Windows Kits\10\bin"
    if (-not (Test-Path -LiteralPath $kitsRoot -PathType Container)) {
        Fail-Gate "Windows SDK bin directory is unavailable"
    }
    $versions = @(Get-ChildItem -LiteralPath $kitsRoot -Directory |
        Where-Object { $_.Name -match '^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$' } |
        Sort-Object { [version]$_.Name } -Descending)
    foreach ($directory in $versions) {
        $candidate = Join-Path $directory.FullName "x64\$Name"
        if (Test-Path -LiteralPath $candidate -PathType Leaf) { return $candidate }
    }
    $legacy = Join-Path $kitsRoot "x64\$Name"
    if (Test-Path -LiteralPath $legacy -PathType Leaf) { return $legacy }
    Fail-Gate "$Name was not found"
}

function Reject-TestOnlyCiIdentity(
    [System.Security.Cryptography.X509Certificates.X509Certificate2]$Certificate
) {
    if ($Certificate.Subject -ceq $TestOnlyCiSubject) {
        Fail-Gate "test-only CI Authenticode identity is forbidden"
    }
    if ($Certificate.Subject -ceq $Certificate.Issuer) {
        Fail-Gate "self-signed Authenticode identity is forbidden"
    }
}

if ([System.Environment]::OSVersion.Platform -ne [System.PlatformID]::Win32NT) {
    Fail-Gate "signed artifact reinspection requires a real Windows host"
}
if ([IO.Path]::GetFileName($StandardExe) -cne "superconnect.exe" -or
    [IO.Path]::GetExtension($Msix) -cne ".msix") {
    Fail-Gate "expected Standard EXE and MSIX inputs"
}
if ($SourceGitSha -cnotmatch '^[0-9a-f]{40}$' -or
    $PackageName -cnotmatch '^[A-Za-z0-9][A-Za-z0-9.-]{2,49}$' -or
    [string]::IsNullOrWhiteSpace($Publisher)) {
    Fail-Gate "source or package identity is invalid"
}
$thumbprint = ($ExpectedSignerThumbprint -replace '\s', '').ToUpperInvariant()
$certificateSha256 = $ExpectedCertificateSha256.ToLowerInvariant()
if ($thumbprint -notmatch '^[0-9A-F]{40}$' -or $certificateSha256 -notmatch '^[0-9a-f]{64}$') {
    Fail-Gate "expected signer fingerprints are invalid"
}

$artifactGate = Join-Path $PSScriptRoot "tests\check_product_artifacts.ps1"
$observerGate = Join-Path $PSScriptRoot "tests\check_core_abi_observer_products.ps1"
$builder = Join-Path $PSScriptRoot "build-store-msix.ps1"
$receiptTool = Join-Path $PSScriptRoot "..\tools\windows_release_receipt.py"
$manifestBinder = Join-Path $PSScriptRoot "..\tools\windows_release_manifest_v3.py"
$coreOracle = Join-Path $PSScriptRoot "..\tools\core_abi_behavior_evidence.py"
foreach ($required in @(
    $StandardExe, $StandardMap, $Msix, $InspectionReceipt, $artifactGate, $observerGate,
    $builder, $receiptTool, $manifestBinder, $coreOracle
)) { Require-File $required "signed reinspection input" }

$python = (Get-Command python.exe -ErrorAction Stop).Source
$makeAppx = Find-SdkTool "makeappx.exe"
$signTool = Find-SdkTool "signtool.exe"
$exeSignature = Get-AuthenticodeSignature -LiteralPath $StandardExe
$msixSignature = Get-AuthenticodeSignature -LiteralPath $Msix
foreach ($signature in @($exeSignature, $msixSignature)) {
    if ($null -eq $signature.SignerCertificate) {
        Fail-Gate "trusted timestamped Authenticode signature is required"
    }
    Reject-TestOnlyCiIdentity $signature.SignerCertificate
    if ($signature.Status -ne [System.Management.Automation.SignatureStatus]::Valid -or
        $signature.SignerCertificate.Thumbprint.ToUpperInvariant() -cne $thumbprint -or
        (Certificate-Sha256 $signature.SignerCertificate) -cne $certificateSha256 -or
        $null -eq $signature.TimeStamperCertificate) {
        Fail-Gate "trusted timestamped Authenticode signature is required"
    }
}

& $artifactGate -StandardExe $StandardExe -StandardMap $StandardMap `
    -ExpectedSignerThumbprint $thumbprint
if ($LASTEXITCODE -ne 0) { Fail-Gate "Standard EXE product inspection failed" }
$architectureTarget = if ($Architecture -ceq "x64") { "x86_64" } else { "arm64" }
$workspace = Join-Path ([IO.Path]::GetDirectoryName([IO.Path]::GetFullPath($Msix))) `
    (".superconnect-reinspect." + [Guid]::NewGuid().ToString("N"))
try {
    [IO.Directory]::CreateDirectory($workspace) | Out-Null
    $observation = Join-Path $workspace "core-observation.json"
    & $observerGate -StandardExe $StandardExe -PythonExecutable $python -Oracle $coreOracle `
        -Architecture $architectureTarget -ObservationOutput $observation
    if ($LASTEXITCODE -ne 0) { Fail-Gate "Windows Core ABI observer failed" }
    & $python $receiptTool verify --receipt $InspectionReceipt --msix $Msix `
        --source-sha $SourceGitSha --certificate-sha256 $certificateSha256 --require-timestamp
    if ($LASTEXITCODE -ne 0) { Fail-Gate "canonical Windows inspection receipt failed" }
    $receipt = Get-Content -LiteralPath $InspectionReceipt -Raw | ConvertFrom-Json
    if ($receipt.artifact.packageName -cne $PackageName -or
        $receipt.artifact.publisher -cne $Publisher -or
        $receipt.artifact.architecture -cne $Architecture -or
        $receipt.core.observationSha256 -cne (Get-Sha256 $observation)) {
        Fail-Gate "receipt identity or Core observation differs from reinspection"
    }
    $unpacked = Join-Path $workspace "unpacked"
    $unpackText = & $makeAppx unpack /p $Msix /d $unpacked /o 2>&1 | Out-String
    if ($LASTEXITCODE -ne 0) { Fail-Gate "makeappx unpack failed`n$unpackText" }
    if ((Get-Sha256 (Join-Path $unpacked "superconnect.exe")) -cne (Get-Sha256 $StandardExe)) {
        Fail-Gate "MSIX does not contain the inspected Standard EXE"
    }
    [xml]$manifest = Get-Content -LiteralPath (Join-Path $unpacked "AppxManifest.xml") -Raw
    $identity = $manifest.Package.Identity
    if ($identity.Name -cne $PackageName -or $identity.Publisher -cne $Publisher -or
        $identity.ProcessorArchitecture -cne $Architecture) {
        Fail-Gate "MSIX package identity differs from expected release identity"
    }
    & $signTool verify /pa /all /v $Msix 2>&1 | Out-Null
    if ($LASTEXITCODE -ne 0) { Fail-Gate "signtool MSIX verification failed" }
    Write-Output "windows_signed_reinspection_valid sourceSha=$SourceGitSha msixSha256=$(Get-Sha256 $Msix) binder=$manifestBinder"
} finally {
    if ([IO.Directory]::Exists($workspace)) { [IO.Directory]::Delete($workspace, $true) }
}
