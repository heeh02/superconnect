param(
    [Parameter(Mandatory = $true)]
    [string]$StandardExe,
    [Parameter(Mandatory = $true)]
    [string]$ThumbprintOutput
)

$ErrorActionPreference = "Stop"
Set-StrictMode -Version Latest

function Fail-Gate([string]$Message) {
    throw "windows_ci_authenticode_signer: $Message"
}

function Find-SignTool {
    $command = Get-Command signtool.exe -ErrorAction SilentlyContinue
    if ($null -ne $command) {
        return $command.Source
    }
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

if ([System.Environment]::OSVersion.Platform -ne [System.PlatformID]::Win32NT) {
    Fail-Gate "CI Authenticode fixture requires Windows"
}
if (-not (Test-Path -LiteralPath $StandardExe -PathType Leaf)) {
    Fail-Gate "artifact missing: $StandardExe"
}
if ([IO.Path]::GetFileName($StandardExe) -cne "superconnect.exe") {
    Fail-Gate "only the physical Standard product output may be signed"
}

$certificate = New-SelfSignedCertificate `
    -Type CodeSigningCert `
    -Subject "CN=Superconnect Windows CI Authenticode Gate" `
    -CertStoreLocation "Cert:\CurrentUser\My" `
    -KeyAlgorithm RSA `
    -KeyLength 2048 `
    -HashAlgorithm SHA256 `
    -KeyExportPolicy NonExportable `
    -NotAfter (Get-Date).AddDays(1)
if ($null -eq $certificate) {
    Fail-Gate "ephemeral code-signing certificate was not created"
}

$rootStore = [System.Security.Cryptography.X509Certificates.X509Store]::new(
    "Root",
    [System.Security.Cryptography.X509Certificates.StoreLocation]::CurrentUser
)
try {
    $rootStore.Open([System.Security.Cryptography.X509Certificates.OpenFlags]::ReadWrite)
    $rootStore.Add($certificate)
} finally {
    $rootStore.Close()
}

$signTool = Find-SignTool
$signText = & $signTool sign /fd SHA256 /sha1 $certificate.Thumbprint $StandardExe 2>&1 |
    Out-String
if ($LASTEXITCODE -ne 0) {
    Fail-Gate "signtool sign failed for $StandardExe`n$signText"
}
$verifyText = & $signTool verify /pa /all /v $StandardExe 2>&1 | Out-String
$verifyExit = $LASTEXITCODE
$signature = Get-AuthenticodeSignature -LiteralPath $StandardExe
if ($verifyExit -ne 0 -or
    $signature.Status -ne [System.Management.Automation.SignatureStatus]::Valid -or
    $null -eq $signature.SignerCertificate -or
    $signature.SignerCertificate.Thumbprint.ToUpperInvariant() -cne
        $certificate.Thumbprint.ToUpperInvariant()) {
    Fail-Gate "signed Standard artifact failed Authenticode verification`n$verifyText"
}

$outputPath = [IO.Path]::GetFullPath($ThumbprintOutput)
$outputDirectory = [IO.Path]::GetDirectoryName($outputPath)
if (-not [IO.Directory]::Exists($outputDirectory)) {
    Fail-Gate "thumbprint output directory does not exist"
}
$temporary = Join-Path $outputDirectory ".windows-ci-signer.$PID.tmp"
try {
    $utf8 = New-Object System.Text.UTF8Encoding($false)
    [IO.File]::WriteAllText(
        $temporary,
        ($certificate.Thumbprint.ToUpperInvariant() + [Environment]::NewLine),
        $utf8
    )
    if ([IO.File]::Exists($outputPath)) {
        [IO.File]::Replace($temporary, $outputPath, $null, $true)
    } else {
        [IO.File]::Move($temporary, $outputPath)
    }
} finally {
    if ([IO.File]::Exists($temporary)) {
        [IO.File]::Delete($temporary)
    }
}

Write-Output "PASS: Windows CI physical Standard output signed with ephemeral Authenticode"
