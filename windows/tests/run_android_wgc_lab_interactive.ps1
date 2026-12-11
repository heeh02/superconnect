[CmdletBinding()]
param(
    [string] $LabExe,
    [string] $HostName,
    [int] $Port = 0,
    [string] $PresentedSignal,
    [int] $MonitorIndex = -1
)

$ErrorActionPreference = "Stop"
$executionTimeoutSeconds = 120

if ([string]::IsNullOrWhiteSpace($LabExe) -or
    [string]::IsNullOrWhiteSpace($HostName) -or
    $Port -lt 1 -or $Port -gt 65535 -or
    [string]::IsNullOrWhiteSpace($PresentedSignal) -or
    $MonitorIndex -lt 0) {
    Write-Output "SKIP: requires -LabExe EXE -HostName HOST -Port PORT -PresentedSignal PATH -MonitorIndex INDEX"
    exit 77
}

$identity = [System.Security.Principal.WindowsIdentity]::GetCurrent()
if ($identity.IsSystem -or [string]::IsNullOrWhiteSpace($identity.Name)) {
    throw "The real-WGC lab task requires the current non-SYSTEM user."
}

$resolvedExe = (Resolve-Path -LiteralPath $LabExe).Path
if ([System.IO.Path]::GetExtension($resolvedExe) -ine ".exe") {
    throw "LabExe must resolve to the Windows lab executable."
}
$signalParent = Split-Path -Parent $PresentedSignal
if ([string]::IsNullOrWhiteSpace($signalParent) -or
    -not (Test-Path -LiteralPath $signalParent -PathType Container)) {
    throw "PresentedSignal parent directory must already exist."
}
if (Test-Path -LiteralPath $PresentedSignal) {
    throw "PresentedSignal must not exist before the lab run."
}
$driverLog = Join-Path $signalParent "driver.log"
if (Test-Path -LiteralPath $driverLog) {
    throw "Driver log must be initially absent: $driverLog"
}
if ([string]::IsNullOrWhiteSpace($env:ComSpec) -or
    -not (Test-Path -LiteralPath $env:ComSpec -PathType Leaf)) {
    throw "The current Windows command processor is unavailable."
}
foreach ($value in @($resolvedExe, $HostName, $PresentedSignal, $driverLog)) {
    if ($value.Contains('"') -or $value.Contains('%')) {
        throw "Task arguments must not contain a double quote or percent sign."
    }
}

$taskName = "Superconnect-WgcLab-{0}" -f [guid]::NewGuid().ToString("N")
$registered = $false

try {
    $arguments = '/D /S /C ""{0}" --run --real-wgc --host "{1}" --port {2} --presented-signal "{3}" --monitor-index {4} > "{5}" 2>&1"' -f @(
        $resolvedExe,
        $HostName,
        $Port.ToString([System.Globalization.CultureInfo]::InvariantCulture),
        $PresentedSignal,
        $MonitorIndex.ToString([System.Globalization.CultureInfo]::InvariantCulture),
        $driverLog)
    $actionParameters = @{
        Execute = $env:ComSpec
        Argument = $arguments
        WorkingDirectory = Split-Path -Parent $resolvedExe
    }
    $action = New-ScheduledTaskAction @actionParameters
    $principalParameters = @{
        UserId = $identity.Name
        LogonType = "Interactive"
        RunLevel = "Limited"
    }
    $principal = New-ScheduledTaskPrincipal @principalParameters
    $settingsParameters = @{
        ExecutionTimeLimit = New-TimeSpan -Seconds $executionTimeoutSeconds
        MultipleInstances = "IgnoreNew"
    }
    $settings = New-ScheduledTaskSettingsSet @settingsParameters
    $definition = New-ScheduledTask -Action $action -Principal $principal -Settings $settings

    Register-ScheduledTask -TaskName $taskName -InputObject $definition | Out-Null
    $registered = $true
    $startedAt = Get-Date
    Start-ScheduledTask -TaskName $taskName

    $pollDeadline = [DateTime]::UtcNow.AddSeconds($executionTimeoutSeconds + 5)
    $finished = $false
    do {
        Start-Sleep -Milliseconds 200
        $ownedTask = Get-ScheduledTask -TaskName $taskName
        $taskInfo = Get-ScheduledTaskInfo -TaskName $taskName
        $hasRun = $taskInfo.LastRunTime -ge $startedAt.AddSeconds(-2)
        $finished = $hasRun -and
            $ownedTask.State -ne "Running" -and
            $ownedTask.State -ne "Queued"
    } while (-not $finished -and [DateTime]::UtcNow -lt $pollDeadline)

    if (-not $finished) {
        throw "Interactive real-WGC lab task exceeded its 120 second execution limit."
    }
    if (-not (Test-Path -LiteralPath $driverLog -PathType Leaf)) {
        throw "Interactive real-WGC lab did not create its driver log: $driverLog"
    }
    $driverOutput = Get-Content -LiteralPath $driverLog -Raw
    Write-Output "DRIVER_LOG=$driverLog"
    Write-Output $driverOutput
    Write-Output ("DRIVER_LAST_TASK_RESULT={0}" -f $taskInfo.LastTaskResult)
    if ([int64] $taskInfo.LastTaskResult -ne 0) {
        throw "Interactive real-WGC lab task failed with result $($taskInfo.LastTaskResult)."
    }
    Write-Output "PASS: interactive real-WGC lab task completed as $($identity.Name)."
}
finally {
    if ($registered) {
        $ownedTask = Get-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue
        if ($null -ne $ownedTask) {
            if ($ownedTask.State -eq "Running") {
                Stop-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue
            }
            Unregister-ScheduledTask -TaskName $taskName -Confirm:$false
        }
    }
}
