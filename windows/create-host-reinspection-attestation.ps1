# Toolchain authority: release/TOOLCHAINS.lock.json
param(
    [Parameter(Mandatory = $true)] [string]$HostId,
    [Parameter(Mandatory = $true)] [string]$HostPublicKey,
    [Parameter(Mandatory = $true)] [string]$HostPrivateKey,
    [Parameter(Mandatory = $true)] [string]$SourceGitSha,
    [Parameter(Mandatory = $true)] [string]$ReleaseManifest,
    [Parameter(Mandatory = $true)] [string]$Msix,
    [Parameter(Mandatory = $true)] [string]$ExpectedCertificateSha256,
    [Parameter(Mandatory = $true)] [string]$InspectionReceipt,
    [Parameter(Mandatory = $true)] [string]$StandardExe,
    [Parameter(Mandatory = $true)] [string]$StandardMap,
    [Parameter(Mandatory = $true)] [string]$PackageName,
    [Parameter(Mandatory = $true)] [string]$Publisher,
    [Parameter(Mandatory = $true)] [string]$ExpectedSignerThumbprint,
    [ValidateSet("x64", "arm64")] [string]$Architecture = "x64",
    [Parameter(Mandatory = $true)] [string]$Output,
    [Parameter(Mandatory = $true)] [string]$SignatureOutput
)
$ErrorActionPreference = "Stop"
Set-StrictMode -Version Latest
$namespace = "superconnect-windows-host-reinspection-v1"
foreach ($path in @($HostPublicKey, $HostPrivateKey, $ReleaseManifest, $Msix, $InspectionReceipt, $StandardExe, $StandardMap)) {
    if (-not (Test-Path -LiteralPath $path -PathType Leaf) -or
        ((Get-Item -LiteralPath $path).Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        throw "windows_host_attestation: regular non-symlink input required"
    }
}
if ($SourceGitSha -cnotmatch '^[0-9a-f]{40}$' -or
    $ExpectedCertificateSha256 -cnotmatch '^[0-9a-f]{64}$' -or
    $HostId -cnotmatch '^[a-z0-9][a-z0-9-]*$') {
    throw "windows_host_attestation: invalid identity"
}
$repository = Split-Path -Parent $PSScriptRoot
$actualSha = (& git -C $repository rev-parse HEAD).Trim()
$dirty = & git -C $repository status --porcelain
if ($LASTEXITCODE -ne 0 -or $actualSha -cne $SourceGitSha -or $dirty) {
    throw "windows_host_attestation: exact clean source checkout required"
}
$reinspector = Join-Path $PSScriptRoot "reinspect-signed-release.ps1"
$python = (Get-Command python.exe -ErrorAction Stop).Source
$sourceJson = & $python (Join-Path $repository "tools/gates/windows_inspector_sources.py") --root $repository
if ($LASTEXITCODE -ne 0) { throw "windows_host_attestation: inspector source binding failed" }
$sourceBundle = $sourceJson | ConvertFrom-Json
function Resolve-Tool([string]$name) {
    $command = Get-Command $name -ErrorAction SilentlyContinue
    if ($null -ne $command) { return $command.Source }
    $kitsRoot = Join-Path ${env:ProgramFiles(x86)} "Windows Kits\10\bin"
    if (Test-Path -LiteralPath $kitsRoot -PathType Container) {
        foreach ($directory in @(Get-ChildItem -LiteralPath $kitsRoot -Directory |
            Where-Object { $_.Name -match '^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$' } |
            Sort-Object { [version]$_.Name } -Descending)) {
            $candidate = Join-Path $directory.FullName "x64\$name"
            if (Test-Path -LiteralPath $candidate -PathType Leaf) { return $candidate }
        }
    }
    throw "windows_host_attestation: required tool missing: $name"
}
$toolRows = foreach ($name in @("python.exe", "ssh-keygen.exe", "signtool.exe", "makeappx.exe", "dumpbin.exe")) {
    $tool = Resolve-Tool $name
    [ordered]@{ id = $name; path = $tool; sha256 = (Get-FileHash -LiteralPath $tool -Algorithm SHA256).Hash.ToLowerInvariant(); size = (Get-Item -LiteralPath $tool).Length }
}
$binding = [ordered]@{
    contract = $sourceBundle.contract
    inspectorId = $sourceBundle.inspectorId
    platform = $sourceBundle.platform
    sources = @($sourceBundle.sources)
    tools = @($toolRows)
}
$bindingJson = $binding | ConvertTo-Json -Compress -Depth 5
$sha = [Security.Cryptography.SHA256]::Create()
try { $inspectorDigest = (($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($bindingJson)) | ForEach-Object { $_.ToString('x2') }) -join '') } finally { $sha.Dispose() }
& $reinspector -StandardExe $StandardExe -StandardMap $StandardMap -Msix $Msix `
    -InspectionReceipt $InspectionReceipt -PackageName $PackageName -Publisher $Publisher `
    -ExpectedSignerThumbprint $ExpectedSignerThumbprint `
    -ExpectedCertificateSha256 $ExpectedCertificateSha256 -SourceGitSha $SourceGitSha `
    -Architecture $Architecture | Out-Null
if ($LASTEXITCODE -ne 0) { throw "windows_host_attestation: official reinspection failed" }
foreach ($path in @($Output, $SignatureOutput)) {
    if (Test-Path -LiteralPath $path) { throw "windows_host_attestation: output exists" }
}
$publicKey = ((Get-Content -LiteralPath $HostPublicKey -Raw).Trim() -split '\s+')[0..1] -join ' '
if ($publicKey -cnotmatch '^ssh-ed25519 [A-Za-z0-9+/]+={0,2}$') {
    throw "windows_host_attestation: invalid host public key"
}
$sha = [Security.Cryptography.SHA256]::Create()
try {
    $keyDigest = (($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($publicKey)) |
        ForEach-Object { $_.ToString('x2') }) -join '')
} finally { $sha.Dispose() }
$value = [ordered]@{
    artifactSha256 = (Get-FileHash -LiteralPath $Msix -Algorithm SHA256).Hash.ToLowerInvariant()
    contract = [ordered]@{ name = "superconnect.windows-host-reinspection"; version = 1 }
    hostId = $HostId
    inspectionReceiptSha256 = (Get-FileHash -LiteralPath $InspectionReceipt -Algorithm SHA256).Hash.ToLowerInvariant()
    inspector = $binding
    inspectorDigest = $inspectorDigest
    publicKeySha256 = $keyDigest
    releaseManifestSha256 = (Get-FileHash -LiteralPath $ReleaseManifest -Algorithm SHA256).Hash.ToLowerInvariant()
    signerSha256 = $ExpectedCertificateSha256
    sourceSha = $SourceGitSha
    status = "PASS"
}
$json = $value | ConvertTo-Json -Compress -Depth 3
[IO.File]::WriteAllText($Output, $json + "`n", [Text.UTF8Encoding]::new($false))
& ssh-keygen.exe -Y sign -f $HostPrivateKey -n $namespace $Output | Out-Null
if ($LASTEXITCODE -ne 0) { Remove-Item -LiteralPath $Output; throw "windows_host_attestation: signing failed" }
Move-Item -LiteralPath ($Output + ".sig") -Destination $SignatureOutput
Write-Output "windows_host_attestation_created sourceSha=$SourceGitSha artifactSha256=$($value.artifactSha256)"
