# Toolchain authority: release/TOOLCHAINS.lock.json
param(
    [Parameter(Mandatory = $true)] [string]$StandardExe,
    [Parameter(Mandatory = $true)] [string]$StandardMap,
    [Parameter(Mandatory = $true)] [string]$AssetsDirectory,
    [Parameter(Mandatory = $true)] [string]$Output,
    [Parameter(Mandatory = $true)] [string]$PackageName,
    [Parameter(Mandatory = $true)] [string]$Publisher,
    [Parameter(Mandatory = $true)] [string]$PublisherDisplayName,
    [Parameter(Mandatory = $true)] [string]$CertificateThumbprint,
    [Parameter(Mandatory = $true)] [string]$ExpectedCertificateSha256,
    [Parameter(Mandatory = $true)] [string]$SourceGitSha,
    [Parameter(Mandatory = $true)] [string]$InspectionReceiptOutput,
    [ValidateSet("x64", "arm64")] [string]$Architecture = "x64",
    [string]$CommercialConfig = "",
    [string]$TimestampUrl = ""
)

$ErrorActionPreference = "Stop"
Set-StrictMode -Version Latest

function Fail-Gate([string]$Message) { throw "windows_standard_msix: $Message" }

function Find-SdkTool([string]$Name) {
    $command = Get-Command $Name -ErrorAction SilentlyContinue
    if ($null -ne $command) { return $command.Source }
    $kitsRoot = Join-Path ${env:ProgramFiles(x86)} "Windows Kits\10\bin"
    if (-not (Test-Path -LiteralPath $kitsRoot -PathType Container)) {
        Fail-Gate "Windows SDK bin directory is unavailable"
    }
    $versionDirectories = @(Get-ChildItem -LiteralPath $kitsRoot -Directory |
        Where-Object { $_.Name -match '^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$' } |
        Sort-Object { [version]$_.Name } -Descending)
    foreach ($directory in $versionDirectories) {
        $candidate = Join-Path $directory.FullName "x64\$Name"
        if (Test-Path -LiteralPath $candidate -PathType Leaf) { return $candidate }
    }
    $legacy = Join-Path $kitsRoot "x64\$Name"
    if (Test-Path -LiteralPath $legacy -PathType Leaf) { return $legacy }
    Fail-Gate "$Name was not found"
}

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

function Escape-Xml([string]$Value) {
    return [Security.SecurityElement]::Escape($Value)
}

function Read-Version {
    $header = Join-Path $PSScriptRoot "src\product\release_version.rc.h"
    Require-File $header "release version header"
    $text = Get-Content -LiteralPath $header -Raw
    $version = [regex]::Match($text,
        '(?m)^#define\s+SC_WINDOWS_RELEASE_VERSION\s+"([0-9]+)\.([0-9]+)\.([0-9]+)"\s*$')
    $build = [regex]::Match($text,
        '(?m)^#define\s+SC_WINDOWS_RELEASE_BUILD\s+"([1-9][0-9]*)"\s*$')
    if (-not $version.Success -or -not $build.Success) {
        Fail-Gate "release version header is malformed"
    }
    $parts = @($version.Groups[1].Value, $version.Groups[2].Value,
        $version.Groups[3].Value, $build.Groups[1].Value)
    foreach ($part in $parts) {
        $numeric = [uint32]$part
        if ($numeric -gt 65535) { Fail-Gate "MSIX version component exceeds 65535" }
    }
    return ($parts -join '.')
}

if ([Environment]::OSVersion.Platform -ne [PlatformID]::Win32NT) {
    Fail-Gate "MSIX packaging requires a real Windows host"
}
Require-File $StandardExe "Standard executable"
Require-File $StandardMap "Standard link map"
if ([IO.Path]::GetFileName($StandardExe) -cne "superconnect.exe") {
    Fail-Gate "Standard executable must be named superconnect.exe"
}
if ($PackageName -cnotmatch '^[A-Za-z0-9][A-Za-z0-9.-]{2,49}$') {
    Fail-Gate "Partner Center package name is invalid"
}
if ($SourceGitSha -cnotmatch '^[0-9a-f]{40}([0-9a-f]{24})?$') {
    Fail-Gate "source Git SHA is invalid"
}
if ([string]::IsNullOrWhiteSpace($Publisher) -or
    [string]::IsNullOrWhiteSpace($PublisherDisplayName)) {
    Fail-Gate "publisher identity is incomplete"
}
$outputPath = [IO.Path]::GetFullPath($Output)
if ([IO.Path]::GetExtension($outputPath) -cne ".msix" -or
    [IO.File]::Exists($outputPath) -or [IO.Directory]::Exists($outputPath)) {
    Fail-Gate "output must be a new .msix path"
}
$outputParent = [IO.Path]::GetDirectoryName($outputPath)
if (-not [IO.Directory]::Exists($outputParent) -or
    ((Get-Item -LiteralPath $outputParent).Attributes -band [IO.FileAttributes]::ReparsePoint)) {
    Fail-Gate "output parent must be an existing non-symlink directory"
}
$receiptPath = [IO.Path]::GetFullPath($InspectionReceiptOutput)
if ([IO.Path]::GetExtension($receiptPath) -cne ".json" -or
    [IO.File]::Exists($receiptPath) -or [IO.Directory]::Exists($receiptPath) -or
    [IO.Path]::GetDirectoryName($receiptPath) -cne $outputParent) {
    Fail-Gate "inspection receipt must be a new JSON file beside the MSIX"
}
$thumbprint = ($CertificateThumbprint -replace '\s', '').ToUpperInvariant()
$expectedSha256 = $ExpectedCertificateSha256.ToLowerInvariant()
if ($thumbprint -notmatch '^[0-9A-F]{40}$' -or $expectedSha256 -notmatch '^[0-9a-f]{64}$') {
    Fail-Gate "certificate fingerprints are invalid"
}
$certificatePath = "Cert:\CurrentUser\My\$thumbprint"
if (-not (Test-Path -LiteralPath $certificatePath)) {
    Fail-Gate "certificate is not installed in CurrentUser/My"
}
$certificate = Get-Item -LiteralPath $certificatePath
if (-not $certificate.HasPrivateKey -or $certificate.Subject -cne $Publisher -or
    $certificate.NotBefore -gt (Get-Date) -or $certificate.NotAfter -le (Get-Date)) {
    Fail-Gate "certificate key, subject or validity is invalid"
}
$codeSigning = @($certificate.Extensions |
    Where-Object { $_.Oid.Value -eq '2.5.29.37' } |
    ForEach-Object { $_.EnhancedKeyUsages } |
    ForEach-Object { $_.Value })
if ($codeSigning -notcontains '1.3.6.1.5.5.7.3.3') {
    Fail-Gate "certificate does not permit code signing"
}
if ((Certificate-Sha256 $certificate) -cne $expectedSha256) {
    Fail-Gate "certificate SHA-256 differs from the pinned release identity"
}

$requiredAssets = @{
    "Square44x44Logo.png" = 44
    "Square150x150Logo.png" = 150
    "StoreLogo.png" = 50
}
if (-not (Test-Path -LiteralPath $AssetsDirectory -PathType Container) -or
    ((Get-Item -LiteralPath $AssetsDirectory).Attributes -band
        [IO.FileAttributes]::ReparsePoint)) {
    Fail-Gate "MSIX assets must be in a regular non-symlink directory"
}
Add-Type -AssemblyName System.Drawing
foreach ($name in $requiredAssets.Keys) {
    $asset = Join-Path $AssetsDirectory $name
    Require-File $asset "MSIX asset $name"
    $image = [Drawing.Image]::FromFile($asset)
    try {
        if ($image.Width -ne $requiredAssets[$name] -or
            $image.Height -ne $requiredAssets[$name] -or
            $image.RawFormat.Guid -ne [Drawing.Imaging.ImageFormat]::Png.Guid) {
            Fail-Gate "MSIX asset has wrong PNG dimensions: $name"
        }
    } finally { $image.Dispose() }
}

$artifactGate = Join-Path $PSScriptRoot "tests\check_product_artifacts.ps1"
& $artifactGate -StandardExe $StandardExe -StandardMap $StandardMap `
    -ExpectedSignerThumbprint $thumbprint
if ($LASTEXITCODE -ne 0) { Fail-Gate "Standard EXE artifact gate failed" }
$python = (Get-Command python.exe -ErrorAction Stop).Source
$observerGate = Join-Path $PSScriptRoot "tests\check_core_abi_observer_products.ps1"
$oracle = Join-Path $PSScriptRoot "..\tools\core_abi_behavior_evidence.py"
$receiptTool = Join-Path $PSScriptRoot "..\tools\windows_release_receipt.py"
foreach ($required in @($python, $observerGate, $oracle, $receiptTool)) {
    Require-File $required "Windows release receipt dependency"
}

$makeAppx = Find-SdkTool "makeappx.exe"
$signTool = Find-SdkTool "signtool.exe"
$workspace = Join-Path $outputParent (".superconnect-msix." + [Guid]::NewGuid().ToString("N"))
$layout, $unpacked = Join-Path $workspace "layout", Join-Path $workspace "unpacked"
$staged = Join-Path $workspace ([IO.Path]::GetFileName($outputPath))
$stagedReceipt = Join-Path $workspace "inspection-receipt.json"
$coreObservation = Join-Path $workspace "core-observation.json"
$publishedMsix = $false
$publishedReceipt = $false
try {
    $observerArchitecture = if ($Architecture -ceq "x64") { "x86_64" } else { "arm64" }
    & $observerGate -StandardExe $StandardExe -PythonExecutable $python -Oracle $oracle `
        -Architecture $observerArchitecture -ObservationOutput $coreObservation
    if ($LASTEXITCODE -ne 0) { Fail-Gate "Core ABI observer failed" }
    [IO.Directory]::CreateDirectory((Join-Path $layout "Assets")) | Out-Null
    Copy-Item -LiteralPath $StandardExe -Destination (Join-Path $layout "superconnect.exe")
    if (-not [string]::IsNullOrWhiteSpace($CommercialConfig)) {
        Require-File $CommercialConfig "Windows commercial configuration"
        Copy-Item -LiteralPath $CommercialConfig -Destination (Join-Path $layout "commercial-license-config.json")
    }
    foreach ($name in $requiredAssets.Keys) {
        Copy-Item -LiteralPath (Join-Path $AssetsDirectory $name) `
            -Destination (Join-Path $layout "Assets\$name")
    }
    $version = Read-Version
    $manifest = @"
<?xml version="1.0" encoding="utf-8"?>
<Package xmlns="http://schemas.microsoft.com/appx/manifest/foundation/windows10"
         xmlns:uap="http://schemas.microsoft.com/appx/manifest/uap/windows10"
         xmlns:rescap="http://schemas.microsoft.com/appx/manifest/foundation/windows10/restrictedcapabilities"
         IgnorableNamespaces="uap rescap">
  <Identity Name="$(Escape-Xml $PackageName)" Publisher="$(Escape-Xml $Publisher)"
            Version="$version" ProcessorArchitecture="$Architecture" />
  <Properties>
    <DisplayName>Superconnect</DisplayName>
    <PublisherDisplayName>$(Escape-Xml $PublisherDisplayName)</PublisherDisplayName>
    <Logo>Assets\StoreLogo.png</Logo>
  </Properties>
  <Resources><Resource Language="zh-CN" /></Resources>
  <Dependencies>
    <TargetDeviceFamily Name="Windows.Desktop" MinVersion="10.0.19041.0"
                        MaxVersionTested="10.0.26100.0" />
  </Dependencies>
  <Applications>
    <Application Id="Superconnect" Executable="superconnect.exe"
                 EntryPoint="Windows.FullTrustApplication">
      <uap:VisualElements DisplayName="Superconnect" Description="Superconnect"
          BackgroundColor="transparent" Square44x44Logo="Assets\Square44x44Logo.png"
          Square150x150Logo="Assets\Square150x150Logo.png" />
      <uap:Extensions>
        <uap:Extension Category="windows.protocol">
          <uap:Protocol Name="superconnect">
            <uap:DisplayName>Superconnect checkout callback</uap:DisplayName>
          </uap:Protocol>
        </uap:Extension>
      </uap:Extensions>
    </Application>
  </Applications>
  <Capabilities><rescap:Capability Name="runFullTrust" /></Capabilities>
</Package>
"@
    $utf8 = New-Object Text.UTF8Encoding($false)
    [IO.File]::WriteAllText((Join-Path $layout "AppxManifest.xml"), $manifest, $utf8)
    $packText = & $makeAppx pack /d $layout /p $staged /o 2>&1 | Out-String
    if ($LASTEXITCODE -ne 0) { Fail-Gate "makeappx pack failed`n$packText" }
    $signArgs = @("sign", "/fd", "SHA256", "/sha1", $thumbprint)
    if (-not [string]::IsNullOrWhiteSpace($TimestampUrl)) {
        if ($TimestampUrl -notmatch '^https://') { Fail-Gate "timestamp URL must be HTTPS" }
        $signArgs += @("/tr", $TimestampUrl, "/td", "SHA256")
    }
    $signText = & $signTool @signArgs $staged 2>&1 | Out-String
    if ($LASTEXITCODE -ne 0) { Fail-Gate "signtool package signing failed`n$signText" }
    $verifyText = & $signTool verify /pa /all /v $staged 2>&1 | Out-String
    $signature = Get-AuthenticodeSignature -LiteralPath $staged
    if ($LASTEXITCODE -ne 0 -or
        $signature.Status -ne [System.Management.Automation.SignatureStatus]::Valid -or
        $signature.SignerCertificate.Thumbprint.ToUpperInvariant() -cne $thumbprint -or
        (Certificate-Sha256 $signature.SignerCertificate) -cne $expectedSha256) {
        Fail-Gate "signed MSIX verification failed`n$verifyText"
    }
    $unpackText = & $makeAppx unpack /p $staged /d $unpacked /o 2>&1 | Out-String
    if ($LASTEXITCODE -ne 0) { Fail-Gate "makeappx unpack failed`n$unpackText" }
    if ((Get-Sha256 (Join-Path $unpacked "superconnect.exe")) -cne (Get-Sha256 $StandardExe)) {
        Fail-Gate "MSIX did not retain the inspected Standard executable"
    }
    [xml]$boundManifest = Get-Content -LiteralPath (Join-Path $unpacked "AppxManifest.xml") -Raw
    $identity = $boundManifest.Package.Identity
    if ($identity.Name -cne $PackageName -or $identity.Publisher -cne $Publisher -or
        $identity.Version -cne $version -or $identity.ProcessorArchitecture -cne $Architecture) {
        Fail-Gate "packed MSIX identity differs from the requested Store identity"
    }
    $stagedHash = Get-Sha256 $staged
    $versionParts = $version.Split('.')
    $productVersion = ($versionParts[0..2] -join '.')
    $productBuild = $versionParts[3]
    $timestamped = -not [string]::IsNullOrWhiteSpace($TimestampUrl)
    & $python $receiptTool create `
        --source-sha $SourceGitSha --msix $staged `
        --artifact-name ([IO.Path]::GetFileName($outputPath)) `
        --executable $StandardExe --package-name $PackageName --publisher $Publisher `
        --version $productVersion --build $productBuild --architecture $Architecture `
        --certificate-sha256 $expectedSha256 --certificate-thumbprint $thumbprint `
        --timestamped ($timestamped.ToString().ToLowerInvariant()) `
        --core-observation $coreObservation --output $stagedReceipt
    if ($LASTEXITCODE -ne 0) { Fail-Gate "inspection receipt creation failed" }
    [IO.File]::Move($staged, $outputPath)
    $publishedMsix = $true
    [IO.File]::Move($stagedReceipt, $receiptPath)
    $publishedReceipt = $true
    if ((Get-Sha256 $outputPath) -cne $stagedHash) {
        Fail-Gate "published MSIX changed"
    }
    $finalVerify = & $signTool verify /pa /all /v $outputPath 2>&1 | Out-String
    if ($LASTEXITCODE -ne 0) { Fail-Gate "published MSIX signature failed`n$finalVerify" }
    $verifyArguments = @(
        $receiptTool, "verify", "--receipt", $receiptPath, "--msix", $outputPath,
        "--source-sha", $SourceGitSha, "--certificate-sha256", $expectedSha256
    )
    if ($timestamped) { $verifyArguments += "--require-timestamp" }
    & $python @verifyArguments
    if ($LASTEXITCODE -ne 0) { Fail-Gate "published inspection receipt failed" }
    Write-Output "windows_standard_msix_published:$outputPath"
    Write-Output "sha256=$(Get-Sha256 $outputPath)"
    Write-Output "inspectionReceipt=$receiptPath"
    Write-Output "inspectionReceiptSha256=$(Get-Sha256 $receiptPath)"
} catch {
    if ($publishedReceipt -and [IO.File]::Exists($receiptPath)) {
        [IO.File]::Delete($receiptPath)
    }
    if ($publishedMsix -and [IO.File]::Exists($outputPath)) {
        [IO.File]::Delete($outputPath)
    }
    throw
} finally {
    if ([IO.Directory]::Exists($workspace)) {
        [IO.Directory]::Delete($workspace, $true)
    }
}
