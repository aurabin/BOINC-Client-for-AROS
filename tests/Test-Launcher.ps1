# Automatisierte Tests für den AROS-Wizard. Keine Installation nötig.
# Start: powershell -NoProfile -ExecutionPolicy Bypass -File tests\Test-Launcher.ps1
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$launcher = Join-Path $root 'windows-launcher'
$script = Join-Path $launcher 'AROS.ps1'
$failures = 0

function Check([string]$Name, [bool]$Condition) {
    if ($Condition) { Write-Host "PASS  $Name" } else { Write-Host "FAIL  $Name"; $script:failures++ }
}

$parseErrors = @()
foreach ($file in Get-ChildItem -Path $launcher -Filter *.ps1) {
    $tokens = $null
    $errors = $null
    [void][Management.Automation.Language.Parser]::ParseFile($file.FullName, [ref]$tokens, [ref]$errors)
    $parseErrors += $errors
}
Check 'Alle PowerShell-Skripte sind syntaktisch korrekt' ($parseErrors.Count -eq 0)

$cmdFiles = Get-ChildItem -Path $launcher -Filter *.cmd | ForEach-Object { $_.Name }
$missing = @()
foreach ($cmd in Get-ChildItem -Path $launcher -Filter *.cmd) {
    $text = (Get-Content -LiteralPath $cmd.FullName -Raw) -replace '%~dp0', ''
    foreach ($match in [regex]::Matches($text, '[A-Za-z0-9_-]+\.cmd')) {
        if ($cmdFiles -notcontains $match.Value -and $match.Value -ne $cmd.Name) { $missing += $match.Value }
    }
}
Check 'Alle von .cmd-Dateien aufgerufenen .cmd-Dateien existieren' ($missing.Count -eq 0)

$tracked = git -C $root ls-files 2>$null
$secretHits = @()
foreach ($item in $tracked) {
    $path = Join-Path $root $item
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { continue }
    if ((Get-Item -LiteralPath $path).Length -gt 1MB) { continue }
    if (Select-String -LiteralPath $path -Pattern 'sk-[A-Za-z0-9_\-]{20,}|-----BEGIN [A-Z ]*PRIVATE KEY-----' -Quiet) {
        $secretHits += $item
    }
}
Check 'Keine API-Schlüssel oder privaten Schlüssel in getrackten Dateien' ($secretHits.Count -eq 0)

$nodes = $null
$parseErrors = $null
$ast = [Management.Automation.Language.Parser]::ParseFile($script, [ref]$nodes, [ref]$parseErrors)
$wanted = 'Get-IsoVolumeLabel', 'Get-IsoBootProfile', 'Get-ReleaseOrder'
$definitions = $ast.FindAll({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] }, $true) |
    Where-Object { $wanted -contains $_.Name }
$code = ($definitions | ForEach-Object { $_.Extent.Text }) -join "`n"
. ([scriptblock]::Create($code))

$testDir = Join-Path ([IO.Path]::GetTempPath()) ('aros-test-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $testDir | Out-Null
function New-FakeIso([string]$Name, [string]$Label) {
    $path = Join-Path $testDir $Name
    $bytes = New-Object byte[] (17 * 2048)
    $descriptor = 16 * 2048
    $bytes[$descriptor] = 1
    [Text.Encoding]::ASCII.GetBytes('CD001').CopyTo($bytes, $descriptor + 1)
    $bytes[$descriptor + 6] = 1
    $padded = $Label.PadRight(32)
    [Text.Encoding]::ASCII.GetBytes($padded).CopyTo($bytes, $descriptor + 40)
    [IO.File]::WriteAllBytes($path, $bytes)
    return $path
}

try {
    Check 'ISO-Erkennung: AROS One 64 Bit' ((Get-IsoBootProfile (New-FakeIso 'a.iso' 'AROS_ONE_X86_64')) -eq 'AROSOne64')
    Check 'ISO-Erkennung: AROS One 32 Bit' ((Get-IsoBootProfile (New-FakeIso 'b.iso' 'AROS_ONE_I386')) -eq 'AROSOne32')
    Check 'ISO-Erkennung: Icaros' ((Get-IsoBootProfile (New-FakeIso 'icaros.iso' 'ICAROS')) -eq 'Icaros')
    Check 'ISO-Erkennung: widersprüchliche Kennung wird nicht geraten' ($null -eq (Get-IsoBootProfile (New-FakeIso 'c.iso' 'AROS_I386_X86_64')))
    $broken = Join-Path $testDir 'broken.iso'
    [IO.File]::WriteAllBytes($broken, (New-Object byte[] 40960))
    $rejected = $false
    try { Get-IsoVolumeLabel $broken | Out-Null } catch { $rejected = $true }
    Check 'Ungültige ISO wird abgelehnt' $rejected

    $sorted = @(Get-ReleaseOrder @('202609', '202610', '202609-2'))
    Check 'Neueste Version steht vorn (202610 vor 202609-2 vor 202609)' (($sorted -join ',') -eq '202610,202609-2,202609')
} finally {
    Remove-Item -LiteralPath $testDir -Recurse -Force -ErrorAction SilentlyContinue
}

if ($failures -eq 0) { Write-Host 'LAUNCHER OK'; exit 0 }
Write-Host "LAUNCHER FAIL: $failures"
exit 1
