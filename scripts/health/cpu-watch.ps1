<#
.SYNOPSIS
  Alert when gpubox's CPU is firmware-throttled or hot while idle (the 12-09 100 C incident).

.DESCRIPTION
  Runs on devpc, from any directory, every 5 min as a Command Deck machine schedule. Copies
  cpu-collect.ps1 to the box, runs it over SSH (box key) and judges the JSON it prints:
    throttle   '% Processor Performance' < -PerfBelowPct while load ('% Processor Utility') < -IdleBelowPct
    pump       pumpRpm exactly 0 on the newest 3+ consecutive per-minute log rows: FAILED at once (no
               sustain; blank = unreadable, not 0; a single 0 row does not alert)
    (event 37 is reported but never triggers: it fires ~71 s after every boot and once a day on this box)
    hot        package temperature > -ThresholdC at idle (from the box's per-minute CPU log written by
               cpu-log.ps1; tempC is null when that log is missing or stale)
  A bad reading alone is not an alert (model load after boot throttles briefly): it must persist on
  consecutive checks for -SustainMin minutes (state file under %LOCALAPPDATA%\local-llm). Then the
  run ends FAILED (exit 2) with host, temperature, pump rpm, load, performance, event count,
  since-when and the box's CPU log file to read, so Command Deck raises a schedule incident. An unreachable box is logged and does NOT fail (reboots).
  Logs to %LOCALAPPDATA%\local-llm\cpu-watch.log, trimmed to the last 2000 lines. Changes nothing on
  the box. Never reboots or fixes anything.
  Ends with OK / FAILED and exit code (0 ok, 2 alert or failure).

.PARAMETER PerfBelowPct
  Throttle when performance is below this percent (default 30; the incident sat at ~6, idle healthy is >100).
.PARAMETER IdleBelowPct
  "Idle" means load below this percent (default 20).
.PARAMETER ThresholdC
  Hot when package temperature is above this at idle (default 90).
.PARAMETER SustainMin
  Minutes a bad reading must persist across checks before FAILED (default 5; 0 = first bad check).
.PARAMETER BoxLogDir
  Test hook: CPU log folder on the box passed to cpu-collect -LogDir (default: the real C:ocal-llmogsu).
.PARAMETER DryRun
  Collect nothing; print what would run.
#>
[CmdletBinding()]
param(
  [double]$PerfBelowPct = 30,
  [double]$IdleBelowPct = 20,
  [double]$ThresholdC = 90,
  [int]$SustainMin = 5,
  [string]$HostName = '192.0.2.10',
  [string]$User = 'gpubox',
  [string]$StateDir = (Join-Path $env:LOCALAPPDATA 'local-llm'),
  [string]$BoxLogDir = "",
  [switch]$DryRun
)
Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
$ScriptName = 'cpu-watch'

function Get-BoxReading {
  $key = Join-Path $env:USERPROFILE '.ssh\id_ed25519'
  $ssh = @('-i', $key, '-o', 'ConnectTimeout=15', '-o', 'BatchMode=yes')
  $remoteDir = 'C:/local-llm/scripts/health'
  $local = Join-Path $PSScriptRoot 'cpu-collect.ps1'
  if ((Invoke-Native 'scp.exe' (@('-q') + $ssh + @($local, "$User@${HostName}:$remoteDir/cpu-collect.ps1"))) -ne 0) { return $null }
  $prev = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
  $remoteCmd = 'powershell -NoProfile -ExecutionPolicy Bypass -File C:\local-llm\scripts\health\cpu-collect.ps1'
  if ($BoxLogDir) { $remoteCmd += " -LogDir $BoxLogDir" }
  try { $out = & ssh.exe @ssh "$User@$HostName" $remoteCmd 2>&1 | ForEach-Object { "$_" } } finally { $ErrorActionPreference = $prev }
  $json = @($out | Where-Object { $_ -match '\{.*"perfPct"' }) | Select-Object -Last 1
  if (-not $json) { return $null }
  ($json -replace '^\S+ ', '') | ConvertFrom-Json
}

function Test-Bad($r) {
  $idle = $r.utilPct -lt $IdleBelowPct
  $reasons = @()
  if ($idle -and $r.perfPct -lt $PerfBelowPct) { $reasons += "performance $($r.perfPct)% (< $PerfBelowPct%) at idle: firmware throttling" }
  if ($idle -and $null -ne $r.tempC -and $r.tempC -gt $ThresholdC) { $reasons += "CPU $($r.tempC) C (> $ThresholdC C) at idle" }
  $reasons
}

function Save-Log([string]$Line) {
  New-Item -ItemType Directory -Force -Path $StateDir | Out-Null
  $log = Join-Path $StateDir 'cpu-watch.log'
  Add-Content -LiteralPath $log -Value ('{0} {1}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Line) -Encoding UTF8
  $lines = @(Get-Content -LiteralPath $log)
  if ($lines.Count -gt 2000) { $lines | Select-Object -Last 2000 | Set-Content -LiteralPath $log -Encoding UTF8 }
}

function Invoke-Main {
  if ($DryRun) { Write-Log "DRY RUN: would copy cpu-collect.ps1 to $User@$HostName, run it, and judge (perf<$PerfBelowPct%, idle<$IdleBelowPct%, temp>$ThresholdC C, sustain $SustainMin min)"; return }
  $r = Get-BoxReading
  if (-not $r) { Save-Log 'box unreachable or no reading'; Write-Log 'WARN: box unreachable or no reading (not an alert)'; return }
  $temp = if ($null -ne $r.tempC) { "$($r.tempC) C" } else { 'temp n/a' }
  $pump = if ($null -ne $r.pumpRpm) { "pump $($r.pumpRpm) rpm" } else { 'pump n/a' }
  $hostLabel = "gpubox ($($r.host), $HostName)"
  $summary = "${hostLabel}: CPU temp $temp, $pump, load $($r.utilPct)%, performance $($r.perfPct)%, event37 x$($r.event37)"
  $logRef = if ($r.logFile) { "Per-minute CPU log on gpubox: $($r.logFile)" } else { "Per-minute CPU log on gpubox: none (C:\local-llm\logs\cpu missing; is task local-llm-cpu-log running?)" }
  if ($r.pumpZeroRows -ge 3) {
    Save-Log "PUMP $summary; pump 0 rpm x$($r.pumpZeroRows)"
    throw "ALERT: $hostLabel AIO pump 0 rpm for $($r.pumpZeroRows) consecutive minutes (CPU temp $temp, load $($r.utilPct)%, performance $($r.perfPct)%). $logRef"
  }
  $reasons = @(Test-Bad $r)
  $stateFile = Join-Path $StateDir 'cpu-watch-state.json'
  if (-not $reasons.Count) {
    if (Test-Path -LiteralPath $stateFile) { Remove-Item -LiteralPath $stateFile -Force }
    Save-Log "ok $summary"; Write-Log "healthy: $summary"; return
  }
  $now = Get-Date
  $state = if (Test-Path -LiteralPath $stateFile) { Get-Content -LiteralPath $stateFile -Raw | ConvertFrom-Json } else { $null }
  $since = if ($state) { [datetime]$state.since } else { $now }
  $checks = if ($state) { [int]$state.checks + 1 } else { 1 }
  New-Item -ItemType Directory -Force -Path $StateDir | Out-Null
  @{ since = $since.ToString('o'); checks = $checks } | ConvertTo-Json -Compress | Set-Content -LiteralPath $stateFile -Encoding UTF8
  $mins = [math]::Round(($now - $since).TotalMinutes, 1)
  Save-Log "BAD ($checks checks, $mins min) $summary; $($reasons -join '; ')"
  if ($SustainMin -gt 0 -and ($checks -lt 2 -or $mins -lt $SustainMin)) { Write-Log "bad reading $checks, not sustained yet ($mins of $SustainMin min): $summary"; return }
  throw "ALERT: $($reasons -join '; '). Since $($since.ToString('yyyy-MM-dd HH:mm')) local ($mins min, $checks checks). $summary. $logRef"
}

# ---- run block (inline by design: every scripts/<area>/<verb>.ps1 carries the same ~20 lines) ----
function Write-Log([string]$Message) {
  Write-Host ('{0} {1}' -f (Get-Date -Format 'HH:mm:ss'), $Message)
}
function Complete-Run([int]$Code, [string]$Reason) {
  if ($Reason) { Write-Log "STOPPED: $Reason" }
  Write-Log $(if ($Code -eq 0) { 'OK' } else { "FAILED (exit $Code)" })
  exit $Code
}
function Invoke-Native([string]$Exe, [string[]]$ArgList) {
  $prev = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
  try { & $Exe @ArgList 2>&1 | Out-Null; return [int]$LASTEXITCODE } finally { $ErrorActionPreference = $prev }
}
try { Invoke-Main } catch { Complete-Run 2 $_.Exception.Message }
Complete-Run 0
