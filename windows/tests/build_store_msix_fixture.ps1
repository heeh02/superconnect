param(
    [Parameter(Mandatory = $true)] [string]$StandardExe,
    [Parameter(Mandatory = $true)] [string]$StandardMap,
    [Parameter(Mandatory = $true)] [string]$ThumbprintFile,
    [Parameter(Mandatory = $true)] [string]$Output
)

$ErrorActionPreference = "Stop"
Set-StrictMode -Version Latest

function Fail-Fixture([string]$Message) { throw "windows_msix_fixture: $Message" }
function Certificate-Sha256(
    [System.Security.Cryptography.X509Certificates.X509Certificate2]$Certificate
) {
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try { $bytes = $sha.ComputeHash($Certificate.RawData) } finally { $sha.Dispose() }
    return (($bytes | ForEach-Object { $_.ToString("x2") }) -join '')
}
function Write-Png([string]$Path, [int]$Size) {
    $image = [Drawing.Bitmap]::new($Size, $Size)
    try {
        $graphics = [Drawing.Graphics]::FromImage($image)
        try {
            $graphics.Clear([Drawing.Color]::FromArgb(18, 24, 38))
            $brush = [Drawing.SolidBrush]::new([Drawing.Color]::FromArgb(58, 166, 255))
            try { $graphics.FillEllipse($brush, 4, 4, $Size - 8, $Size - 8) } finally { $brush.Dispose() }
        } finally { $graphics.Dispose() }
        $image.Save($Path, [Drawing.Imaging.ImageFormat]::Png)
    } finally { $image.Dispose() }
}

$thumbprint = (Get-Content -LiteralPath $ThumbprintFile -Raw).Trim().ToUpperInvariant()
if ($thumbprint -notmatch '^[0-9A-F]{40}$') { Fail-Fixture "thumbprint is invalid" }
$certificate = Get-Item -LiteralPath "Cert:\CurrentUser\My\$thumbprint"
$certificateSha256 = Certificate-Sha256 $certificate
$outputPath = [IO.Path]::GetFullPath($Output)
$outputParent = [IO.Path]::GetDirectoryName($outputPath)
$receiptPath = "$outputPath.inspection.json"
$sourceSha = (& git -C (Join-Path $PSScriptRoot "..\..") rev-parse HEAD).Trim()
if ($LASTEXITCODE -ne 0 -or $sourceSha -notmatch '^[0-9a-f]{40}$') {
    Fail-Fixture "source SHA is unavailable"
}
$assets = Join-Path $outputParent "msix-assets"
[IO.Directory]::CreateDirectory($assets) | Out-Null
Add-Type -AssemblyName System.Drawing
Write-Png (Join-Path $assets "Square44x44Logo.png") 44
Write-Png (Join-Path $assets "Square150x150Logo.png") 150
Write-Png (Join-Path $assets "StoreLogo.png") 50
$builder = Join-Path $PSScriptRoot "..\build-store-msix.ps1"
$powershell = (Get-Command powershell.exe -ErrorAction Stop).Source
$arguments = @(
    "-NoProfile", "-ExecutionPolicy", "Bypass", "-File", $builder,
    "-StandardExe", $StandardExe, "-StandardMap", $StandardMap,
    "-AssetsDirectory", $assets, "-Output", $outputPath,
    "-PackageName", "Superconnect.Standard.CI",
    "-Publisher", $certificate.Subject,
    "-PublisherDisplayName", "Superconnect CI",
    "-CertificateThumbprint", $thumbprint,
    "-ExpectedCertificateSha256", $certificateSha256,
    "-SourceGitSha", $sourceSha,
    "-InspectionReceiptOutput", $receiptPath,
    "-Architecture", "x64"
)
& $powershell @arguments
if ($LASTEXITCODE -ne 0 -or -not (Test-Path -LiteralPath $outputPath -PathType Leaf) -or
    -not (Test-Path -LiteralPath $receiptPath -PathType Leaf)) {
    Fail-Fixture "signed MSIX was not produced"
}
$before = (Get-FileHash -LiteralPath $outputPath -Algorithm SHA256).Hash
$receiptBefore = (Get-FileHash -LiteralPath $receiptPath -Algorithm SHA256).Hash
& $powershell @arguments *> (Join-Path $outputParent "msix-no-replace.log")
if ($LASTEXITCODE -eq 0 -or
    (Get-FileHash -LiteralPath $outputPath -Algorithm SHA256).Hash -cne $before -or
    (Get-FileHash -LiteralPath $receiptPath -Algorithm SHA256).Hash -cne $receiptBefore) {
    Fail-Fixture "existing MSIX was replaced or accepted"
}
Write-Png (Join-Path $assets "Square44x44Logo.png") 43
$badOutput = Join-Path $outputParent "Superconnect.Standard.CI.bad.msix"
$badReceipt = "$badOutput.inspection.json"
$badArguments = $arguments.Clone()
$badArguments[[Array]::IndexOf($badArguments, $outputPath)] = $badOutput
$badArguments[[Array]::IndexOf($badArguments, $receiptPath)] = $badReceipt
& $powershell @badArguments *> (Join-Path $outputParent "msix-bad-asset.log")
if ($LASTEXITCODE -eq 0 -or (Test-Path -LiteralPath $badOutput) -or
    (Test-Path -LiteralPath $badReceipt)) {
    Fail-Fixture "wrong-size MSIX asset was accepted"
}
Write-Output "PASS: Windows Standard signed MSIX build, identity, assets, and no-replace publication"
