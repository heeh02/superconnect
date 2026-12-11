param(
    [Parameter(Mandatory = $true)] [string]$TokenDirectory,
    [Parameter(Mandatory = $true)] [string]$StandardMap,
    [switch]$FixtureOnly,
    [string]$FixtureContract = ""
)

function Read-Forbidden-Symbols([string]$Path) {
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { Fail-Gate "forbid-token file missing: $Path" }
    $symbols = @(Get-Content -LiteralPath $Path | ForEach-Object { $_.Trim() })
    if ($symbols.Count -eq 0) { Fail-Gate "forbid-token file is empty" }
    $seen = @{}
    foreach ($symbol in $symbols) {
        if ([string]::IsNullOrWhiteSpace($symbol) -or
            $symbol -notmatch '^[A-Za-z_][A-Za-z0-9_]*$' -or $seen.ContainsKey($symbol)) {
            Fail-Gate "invalid or duplicate forbid token: $symbol"
        }
        $seen[$symbol] = $true
    }
    return $symbols
}

function Read-Link-MapSnapshot([string]$Path) {
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { Fail-Gate "final link map missing: $Path" }
    $bytes = [IO.File]::ReadAllBytes($Path)
    if ($bytes.Count -eq 0) { Fail-Gate "final link map is empty: $Path" }
    $sha = [Security.Cryptography.SHA256]::Create()
    try {
        $digest = [BitConverter]::ToString($sha.ComputeHash($bytes)).Replace("-", "").ToLowerInvariant()
    } finally { $sha.Dispose() }
    return [PSCustomObject]@{
        Text = [Text.Encoding]::GetEncoding(28591).GetString($bytes)
        Sha256 = $digest
    }
}

function Get-IdentifierPattern([string]$Identifier) {
    return "(?<![A-Za-z0-9_])" + [regex]::Escape($Identifier) + "(?![A-Za-z0-9_])"
}

function Assert-Removed-Code-Absent($MapTexts, $Symbols) {
    foreach ($mapText in $MapTexts) {
        foreach ($symbol in $Symbols) {
            Forbid-Match $mapText ("(?im)" + (Get-IdentifierPattern $symbol)) `
                "final artifact evidence contains removed compatibility symbol $symbol"
        }
    }
}

$removedCoreAbiSymbols = @(
    Read-Forbidden-Symbols (Join-Path $TokenDirectory "removed_core_abi_forbid_tokens.txt")
)
$symbols = @(Read-Forbidden-Symbols (Join-Path $TokenDirectory "core_policy_shadow_forbid_tokens.txt")) +
    @(Read-Forbidden-Symbols (Join-Path $TokenDirectory "capability_intent_codec_forbid_tokens.txt")) +
    $removedCoreAbiSymbols
if ($FixtureOnly.IsPresent) {
    if ($FixtureContract -cne "superconnect.windows.removed-code-map-fixture.v1") {
        Fail-Gate "removed-code evidence-only mode is restricted to its fixture contract"
    }
    $cleanIdentifiers = ($removedCoreAbiSymbols | ForEach-Object { "${_}_v1 my_${_}" }) -join " "
    Assert-Removed-Code-Absent @("exports symbols $cleanIdentifiers") $removedCoreAbiSymbols
    foreach ($symbol in $removedCoreAbiSymbols) {
        $insertOneRejected = $false
        try {
            Assert-Removed-Code-Absent @("exports`nsymbols`n$symbol") @($symbol)
        } catch {
            $insertOneRejected = $_.Exception.Message -match [regex]::Escape(
                "final artifact evidence contains removed compatibility symbol $symbol"
            )
        }
        if (-not $insertOneRejected) { Fail-Gate "removed-code PE insert-one fixture failed: $symbol" }
    }
} elseif (-not [string]::IsNullOrWhiteSpace($FixtureContract)) {
    Fail-Gate "fixture contract is invalid in the production artifact path"
}
$standardSnapshot = Read-Link-MapSnapshot $StandardMap
Assert-Removed-Code-Absent @($standardSnapshot.Text) $symbols
[PSCustomObject]@{ Symbols = $symbols; Standard = $standardSnapshot }
