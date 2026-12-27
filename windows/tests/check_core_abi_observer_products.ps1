param(
    [Parameter(Mandatory = $true)]
    [string]$StandardExe,
    [Parameter(Mandatory = $true)]
    [string]$PythonExecutable,
    [Parameter(Mandatory = $true)]
    [string]$Oracle,
    [ValidateSet("x86_64", "arm64")]
    [string]$Architecture = "x86_64",
    [string]$ObservationOutput = ""
)

$ErrorActionPreference = "Stop"
Set-StrictMode -Version Latest

$ObserverFlag = "--superconnect-core-abi-observe-v1"
$MalformedExit = 64

function Fail-Gate([string]$Message) {
    throw "windows_core_abi_observer_gate: $Message"
}

function Require-File([string]$Path, [string]$Label) {
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        Fail-Gate "$Label missing: $Path"
    }
}

function Get-Digest([string]$Path) {
    return (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant()
}

function Quote-ProcessArgument([string]$Value) {
    $builder = [Text.StringBuilder]::new()
    [void]$builder.Append('"')
    $slashes = 0
    foreach ($character in $Value.ToCharArray()) {
        if ($character -eq '\') {
            $slashes += 1
            continue
        }
        if ($character -eq '"') {
            [void]$builder.Append(('\' * (($slashes * 2) + 1)))
            [void]$builder.Append('"')
        } else {
            [void]$builder.Append(('\' * $slashes))
            [void]$builder.Append($character)
        }
        $slashes = 0
    }
    [void]$builder.Append(('\' * ($slashes * 2)))
    [void]$builder.Append('"')
    return $builder.ToString()
}

function Invoke-HeadlessProduct(
    [string]$Executable,
    [string[]]$Arguments,
    [string]$Label
) {
    $start = [Diagnostics.ProcessStartInfo]::new()
    $start.FileName = (Resolve-Path -LiteralPath $Executable).Path
    $start.Arguments = (($Arguments | ForEach-Object {
        Quote-ProcessArgument $_
    }) -join ' ')
    $start.UseShellExecute = $false
    $start.CreateNoWindow = $true
    $process = [Diagnostics.Process]::new()
    $process.StartInfo = $start
    if (-not $process.Start()) {
        Fail-Gate "$Label failed to start"
    }
    $deadline = [DateTime]::UtcNow.AddSeconds(15)
    while (-not $process.WaitForExit(25)) {
        $process.Refresh()
        # A short-lived process can exit between Refresh and the handle read.
        # PowerShell can then return $null, which is unequal to IntPtr.Zero.
        $mainWindow = $process.MainWindowHandle
        if ($null -eq $mainWindow) {
            if ($process.WaitForExit(0)) { break }
            try { $process.Kill(); $process.WaitForExit() } catch {}
            Fail-Gate "$Label live process window state is unavailable"
        }
        if ($mainWindow -ne [IntPtr]::Zero) {
            try { $process.Kill(); $process.WaitForExit() } catch {}
            Fail-Gate "$Label created a GUI window"
        }
        if ([DateTime]::UtcNow -ge $deadline) {
            try { $process.Kill(); $process.WaitForExit() } catch {}
            Fail-Gate "$Label did not exit through the hidden branch"
        }
    }
    $exitCode = $process.ExitCode
    $process.Dispose()
    return $exitCode
}

function Invoke-Oracle([string]$ProbeOutput, [string]$Label) {
    & $PythonExecutable $Oracle verify-probe `
        --probe-output $ProbeOutput `
        --platform windows `
        --architecture $Architecture
    if ($LASTEXITCODE -ne 0) {
        Fail-Gate "$Label raw observation failed the Python/vector oracle"
    }
}

function Observe-Product(
    [string]$Executable,
    [string]$Output,
    [string]$Label
) {
    [IO.File]::WriteAllText($Output, "incomplete sentinel")
    $exitCode = Invoke-HeadlessProduct `
        $Executable @($ObserverFlag, $Output) "$Label observer"
    if ($exitCode -ne 0) {
        Fail-Gate "$Label observer exited with $exitCode"
    }
    Require-File $Output "$Label raw observation"
    Invoke-Oracle $Output $Label
}

function Reject-MalformedCommand(
    [string]$Executable,
    [string[]]$Arguments,
    [string]$UnexpectedOutput,
    [string]$Label
) {
    $exitCode = Invoke-HeadlessProduct $Executable $Arguments $Label
    if ($exitCode -ne $MalformedExit) {
        Fail-Gate "$Label exited with $exitCode instead of $MalformedExit"
    }
    if (Test-Path -LiteralPath $UnexpectedOutput) {
        Fail-Gate "$Label wrote output for a malformed command"
    }
}

Require-File $StandardExe "Standard executable"
Require-File $PythonExecutable "Python executable"
Require-File $Oracle "Python/vector oracle"
$observationPath = ""
if (-not [string]::IsNullOrWhiteSpace($ObservationOutput)) {
    $observationPath = [IO.Path]::GetFullPath($ObservationOutput)
    $observationParent = [IO.Path]::GetDirectoryName($observationPath)
    if ([IO.Path]::GetExtension($observationPath) -cne ".json" -or
        [IO.File]::Exists($observationPath) -or [IO.Directory]::Exists($observationPath) -or
        -not [IO.Directory]::Exists($observationParent) -or
        ((Get-Item -LiteralPath $observationParent).Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        Fail-Gate "ObservationOutput must be a new JSON file in a regular directory"
    }
}
$StandardExe = (Resolve-Path -LiteralPath $StandardExe).Path
if ([IO.Path]::GetFileName($StandardExe) -cne "superconnect.exe") {
    Fail-Gate "only the physical Standard product output may be observed"
}

$standardBefore = Get-Digest $StandardExe
$fixtureRoot = Join-Path `
    ([IO.Path]::GetTempPath()) `
    ("superconnect-core-abi-observer-" + [Guid]::NewGuid().ToString("N"))
[void][IO.Directory]::CreateDirectory($fixtureRoot)

try {
    $standardOutput = Join-Path $fixtureRoot "standard.json"
    Observe-Product $StandardExe $standardOutput "Standard"
    if (-not [string]::IsNullOrWhiteSpace($observationPath)) {
        [IO.File]::Copy($standardOutput, $observationPath, $false)
        if ((Get-Digest $observationPath) -cne (Get-Digest $standardOutput)) {
            Fail-Gate "published observation changed"
        }
    }

    $missingOutput = Join-Path $fixtureRoot "missing-output.json"
    Reject-MalformedCommand $StandardExe @($ObserverFlag) $missingOutput `
        "Standard missing-output command"
    $extraOutput = Join-Path $fixtureRoot "extra-output.json"
    Reject-MalformedCommand $StandardExe @($ObserverFlag, $extraOutput, "extra") `
        $extraOutput "Standard extra-argument command"
    $prefixOutput = Join-Path $fixtureRoot "prefix-output.json"
    Reject-MalformedCommand $StandardExe @("$ObserverFlag=prefix-output.json") `
        $prefixOutput "Standard flag-prefix command"

    $temporaryLeaks = @(Get-ChildItem -LiteralPath $fixtureRoot -File |
        Where-Object { $_.Name -like "*.superconnect-core-abi.tmp.*" })
    if ($temporaryLeaks.Count -ne 0) {
        Fail-Gate "atomic observer left temporary files behind"
    }
    if ((Get-Digest $StandardExe) -cne $standardBefore) {
        Fail-Gate "hidden observation changed a product PE"
    }
    Write-Output "PASS: Windows Standard product PE raw Core ABI observer"
} finally {
    if ([IO.Directory]::Exists($fixtureRoot)) {
        [IO.Directory]::Delete($fixtureRoot, $true)
    }
}
