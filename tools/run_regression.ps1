#requires -Version 5.1
<#
.SYNOPSIS
  Repeatable integration / acceptance checks for the Godot Sakuragaoka project.

.DESCRIPTION
  Runs the main scene headless with fixed timestep, a pet demo, an inside-home pose, day/night and
  quality presets, plus the gameplay-audio unit test. Every run gets its own log file via
  --log-file, so it does not depend on user://logs and can run beside other Godot instances.

  Checks (default):
    load             project + bundle + 44 audio streams start without script errors
    cycle            130 s of the 120 s timetable cycle (trains, crossing, konbini, birds, town)
    petdemo          SAKURA_PETDEMO=1: pet interaction audio (bark/whine/chew/pat/paw steps)
    home             player inside the W3 house: interior build + room-tone loop
    night            --time=night preset
    quality_mid/low  --quality=mid and --quality=low presets
    unit_gameplay    tools/tests/test_gameplay_audio.gd (door edge + room-tone fade unit test)

  Optional:
    -WithBench       also run a non-headless --bench=6 FPS/draw-call measurement
    -WithImport      also run --headless --import (needs write access to .godot + audio/*.import)

.EXAMPLE
  pwsh -File tools/run_regression.ps1
  pwsh -File tools/run_regression.ps1 -WithBench -WithImport
#>
param(
    [string]$Project = (Split-Path -Parent $PSScriptRoot),
    [string]$Godot = 'D:\Godot\Godot_v4.7-stable_win64.exe\Godot_v4.7-stable_win64_console.exe',
    [string]$OutDir = '',
    [string]$Report = '',
    [switch]$WithBench,
    [switch]$WithImport,
    [switch]$KeepLogs
)

$ErrorActionPreference = 'Stop'
$Project = (Resolve-Path -LiteralPath $Project).Path
if (-not (Test-Path -LiteralPath $Godot)) { throw "Godot console executable not found: $Godot" }
if ([string]::IsNullOrWhiteSpace($OutDir)) {
    $OutDir = Join-Path ([System.IO.Path]::GetTempPath()) ('sakura-regress-' + (Get-Date -Format 'yyyyMMdd-HHmmss'))
}
if ([string]::IsNullOrWhiteSpace($Report)) { $Report = Join-Path $Project 'docs\regression-report.md' }
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
$ReportDir = Split-Path -Parent $Report
if ($ReportDir -and -not (Test-Path -LiteralPath $ReportDir)) { New-Item -ItemType Directory -Force -Path $ReportDir | Out-Null }

$env:APPDATA = Join-Path $Project '_appdata'
$env:LOCALAPPDATA = Join-Path $Project '_localappdata'
New-Item -ItemType Directory -Force -Path $env:APPDATA, $env:LOCALAPPDATA | Out-Null

$script:Results = @()
$script:SakuraEnvNames = @(
    'SAKURA_AUDIOSTATS', 'SAKURA_AUDIODBG', 'SAKURA_PETDEMO', 'SAKURA_PETDBG',
    'SAKURA_FEEDDBG', 'SAKURA_TREATDBG', 'SAKURA_NOSOUND', 'SAKURA_SYNCBUILD',
    'SAKURA_NOHOME', 'SAKURA_NOPETS', 'SAKURA_KEEPBIN'
)

function Clear-SakuraEnv {
    foreach ($n in $script:SakuraEnvNames) { Remove-Item -Path "Env:$n" -ErrorAction SilentlyContinue }
}

function Run-Case {
    param(
        [string]$Name,
        [string[]]$Arguments,
        [hashtable]$Env = @{},
        [string[]]$MustContain = @(),
        [int[]]$AllowedExit = @(0)
    )
    Clear-SakuraEnv
    foreach ($k in $Env.Keys) { Set-Item -Path "Env:$k" -Value ([string]$Env[$k]) }
    $log = Join-Path $OutDir ($Name + '.log')
    $stdout = Join-Path $OutDir ($Name + '.stdout.log')
    Remove-Item -LiteralPath $log, $stdout -Force -ErrorAction SilentlyContinue
    $fullArgs = @('--path', $Project, '--log-file', $log) + $Arguments
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $prevEap = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    & $Godot @fullArgs *> $stdout
    $code = $LASTEXITCODE
    $ErrorActionPreference = $prevEap
    $sw.Stop()
    $text = ''
    if (Test-Path -LiteralPath $log) { $text = Get-Content -LiteralPath $log -Raw -Encoding UTF8 }
    elseif (Test-Path -LiteralPath $stdout) { $text = Get-Content -LiteralPath $stdout -Raw -Encoding UTF8 }
    $problems = New-Object System.Collections.Generic.List[string]
    if ($AllowedExit -notcontains $code) { $problems.Add("exit=$code") }
    foreach ($needle in $MustContain) {
        if ($text.IndexOf($needle, [System.StringComparison]::Ordinal) -lt 0) { $problems.Add("missing '$needle'") }
    }
    $errorLines = @($text -split "`r?`n" | Where-Object {
        ($_ -match 'SCRIPT ERROR|Parse Error|Failed to load|^ERROR:') -and
        # Known headless/dummy-renderer and sandbox artifacts (not project errors):
        ($_ -notmatch 'Failed to read the root certificate store') -and
        ($_ -notmatch 'Parameter "t" is null') -and
        ($_ -notmatch 'Attempting to initialize the wrong RID') -and
        ($_ -notmatch 'Parameter "mem(_new)?" is null') -and
        ($_ -notmatch 'Failed to open .user://logs')
    })
    if ($errorLines.Count -gt 0) {
        $sample = ($errorLines | Select-Object -First 3) -join ' || '
        $problems.Add('log errors: ' + $sample)
    }
    $passed = ($problems.Count -eq 0)
    $note = if ($passed) { 'ok' } else { ($problems -join '; ') }
    $script:Results += [pscustomobject]@{
        Name = $Name
        Passed = $passed
        Seconds = [Math]::Round($sw.Elapsed.TotalSeconds, 1)
        Note = $note
        Log = $log
    }
    $status = if ($passed) { 'PASS' } else { 'FAIL' }
    Write-Host ("[{0}] {1,-18} {2,6:N1}s  {3}" -f $status, $Name, $sw.Elapsed.TotalSeconds, $note)
}

$unitArgs = @('--headless', '--script', 'res://tools/tests/test_gameplay_audio.gd')
Run-Case -Name 'unit_gameplay' -Arguments $unitArgs -MustContain @('[test:gameplay_audio] PASS failures=0')
Run-Case -Name 'unit_texture_lod' -Arguments @('--headless', '--script', 'res://tools/tests/test_texture_lod.gd') -MustContain @('[test:texture_lod] PASS failures=0')
Run-Case -Name 'unit_hud' -Arguments @('--headless', '--script', 'res://tools/tests/test_hud_controls.gd') -MustContain @('[test:hud] PASS failures=0')
Run-Case -Name 'quality_switch' -Arguments @('--headless', '--script', 'res://tools/tests/test_quality_switch.gd') -MustContain @('[test:quality] PASS failures=0')

Run-Case -Name 'load' -Arguments @('--headless', '--quit-after', '3') -Env @{ SAKURA_AUDIOSTATS = '1' } -MustContain @(
    '[audio] ready: 44 streams', '[world] ready', '[audio] usage'
)

Run-Case -Name 'cycle' -Arguments @('--headless', '--fixed-fps', '60', '--quit-after', '7800', '--', '--pose=-5.5,8,90,0', '--t=0') -Env @{
    SAKURA_AUDIOSTATS = '1'; SAKURA_CHARDBG = '1'
} -MustContain @(
    '[audio] ready: 44 streams',
    '[audio] usage',
    '"trainBrakeA":1', '"trainBrakeB":1', '"departMelody":2',
    '"announceChime":', '"doorChime":', '"doorOpen":', '"doorClose":',
    '"clkHi":', '"clkLo":',
    '[elder]', 'z=27.00', 'yaw=3.14'
)

Run-Case -Name 'petdemo' -Arguments @('--headless', '--fixed-fps', '60', '--quit-after', '1500', '--', '--pose=4,24,180,0') -Env @{
    SAKURA_PETDEMO = '1'; SAKURA_AUDIOSTATS = '1'
} -MustContain @(
    '[audio] usage', '"dogBark', '"dogWhine":', '"eatCrunch":', '"pat":', '"pawStep":'
)

Run-Case -Name 'home' -Arguments @('--headless', '--fixed-fps', '60', '--quit-after', '240', '--', '--pose=-13.5,28.25,90,0') -Env @{
    SAKURA_AUDIODBG = '1'
} -MustContain @(
    '[homew3] interior built', '[gameplay_audio] room tone player ready', '[gameplay_audio] home primed'
)

Run-Case -Name 'night' -Arguments @('--headless', '--quit-after', '180', '--', '--time=night') -MustContain @(
    '[daynight] start=night'
)

Run-Case -Name 'quality_mid' -Arguments @('--headless', '--quit-after', '180', '--', '--quality=mid') -MustContain @(
    '[quality] mid'
)

Run-Case -Name 'quality_low' -Arguments @('--headless', '--quit-after', '180', '--', '--quality=low') -MustContain @(
    '[quality] low'
)

if ($WithBench) {
    foreach ($q in @('high', 'mid', 'low')) {
        Run-Case -Name ('bench_' + $q) -Arguments @('--resolution', '1280x720', '--bench=6', '--', ('--quality=' + $q)) -MustContain @('[bench] 6.0 s:')
    }
}

if ($WithImport) {
    Clear-SakuraEnv
    $log = Join-Path $OutDir 'import.log'
    $stdout = Join-Path $OutDir 'import.stdout.log'
    Remove-Item -LiteralPath $log, $stdout -Force -ErrorAction SilentlyContinue
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $prevEap = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    & $Godot @('--headless', '--path', $Project, '--log-file', $log, '--import') *> $stdout
    $code = $LASTEXITCODE
    $ErrorActionPreference = $prevEap
    $sw.Stop()
    $text = if (Test-Path -LiteralPath $log) { Get-Content -LiteralPath $log -Raw -Encoding UTF8 } else { '' }
    $bad = @($text -split "`r?`n" | Where-Object {
        ($_ -match 'SCRIPT ERROR|Parse Error|Failed to load|^ERROR:') -and
        ($_ -notmatch 'Failed to read the root certificate store') -and
        ($_ -notmatch 'Parameter "t" is null') -and
        ($_ -notmatch 'Attempting to initialize the wrong RID') -and
        ($_ -notmatch 'Parameter "mem(_new)?" is null')
    })
    $pass = ($code -eq 0 -and $bad.Count -eq 0)
    $note = if ($pass) { 'ok' } else { "exit=$code; " + (($bad | Select-Object -First 2) -join ' || ') }
    $script:Results += [pscustomobject]@{ Name = 'import'; Passed = $pass; Seconds = [Math]::Round($sw.Elapsed.TotalSeconds, 1); Note = $note; Log = $log }
    Write-Host ("[{0}] {1,-18} {2,6:N1}s  {3}" -f ($(if ($pass) { 'PASS' } else { 'FAIL' })), 'import', $sw.Elapsed.TotalSeconds, $note)
}

# Put the actual [bench] line into the report notes for the benchmark cases.
foreach ($r in $script:Results) {
    if (($r.Name -like 'bench_*') -and $r.Passed -and (Test-Path -LiteralPath $r.Log)) {
        $bt = Get-Content -LiteralPath $r.Log -Raw -Encoding UTF8
        $m = [regex]::Match($bt, '\[bench\][^\r\n]*')
        if ($m.Success) { $r.Note = $m.Value }
    }
}

Clear-SakuraEnv
$failed = @($script:Results | Where-Object { -not $_.Passed })
$passed = @($script:Results | Where-Object { $_.Passed })
$summary = "{0}/{1} passed" -f $passed.Count, $script:Results.Count
$lines = New-Object System.Collections.Generic.List[string]
$lines.Add('# Regression report')
$lines.Add('')
$lines.Add('- Time: ' + (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'))
$lines.Add('- Project: `' + $Project + '`')
$lines.Add('- Result: **' + $summary + '**')
$lines.Add('- Logs: `' + $OutDir + '`')
$lines.Add('- Not covered: listening / GPU screenshots; bench needs `-WithBench`, import needs `-WithImport`.')
$lines.Add('')
$lines.Add('| Case | Result | Time | Note |')
$lines.Add('|---|---|---|---|')
foreach ($r in $script:Results) {
    $note = ([string]$r.Note).Replace('|', '/')
    $lines.Add(('| {0} | {1} | {2:N1}s | {3} |' -f $r.Name, ($(if ($r.Passed) { 'PASS' } else { 'FAIL' })), $r.Seconds, $note))
}
$lines.Add('')
Set-Content -LiteralPath $Report -Value ($lines -join "`r`n") -Encoding UTF8
Write-Host ''
Write-Host ("REPORT {0}" -f $Report)
Write-Host ("RESULT {0}" -f $summary)
if (-not $KeepLogs) {
    # Keep logs on failure; on success the report already has the summary.
    if ($failed.Count -eq 0) { Remove-Item -LiteralPath $OutDir -Recurse -Force -ErrorAction SilentlyContinue }
}
if ($failed.Count -gt 0) { exit 1 }
exit 0
