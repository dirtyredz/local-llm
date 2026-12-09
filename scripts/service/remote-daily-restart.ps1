<#
.SYNOPSIS
  From devpc: SSH to gpubox and run its daily-restart.ps1 (the 6:00 AM CT restart).

.DESCRIPTION
  Runs on devpc, from any directory (Command Deck machine schedule, cron 0 11 * * * UTC = 6:00 CDT in
  summer, 5:00 CST in winter). It then waits until 06:00 America/Chicago (0 s in summer, ~60 min in
  winter), so nothing needs editing at the daylight-time changes. The schedule's duration limit must
  cover the wait (set to 90 min).
  Uses the box key. daily-restart.ps1 on the box skips the restart while a voice session is
  active. Ends with OK / FAILED and exit code (0 ok or skipped by the box, 2 failed).

.PARAMETER DryRun
  Run the box script with -DryRun (no restart).
#>
[CmdletBinding()]
param(
  [switch]$DryRun,
  [string]$HostName = '192.0.2.10',
  [string]$User = 'gpubox'
)
Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
$ScriptName = 'remote-daily-restart'
$Root = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)

function Wait-UntilCentral6am {
  # Fired at 11:00 UTC: 6:00 CDT (summer, no wait) or 5:00 CST (winter, waits ~60 min).
  $tz = [TimeZoneInfo]::FindSystemTimeZoneById('Central Standard Time')
  $now = [TimeZoneInfo]::ConvertTimeFromUtc([DateTime]::UtcNow, $tz)
  $target = $now.Date.AddHours(6)
  $wait = ($target - $now).TotalSeconds
  if ($wait -le 0 -or $wait -gt 5400) { Write-Log "Central time $($now.ToString('HH:mm')): no wait"; return }
  Write-Log "Central time $($now.ToString('HH:mm')): waiting $([int]$wait) s until 06:00"
  if (-not $DryRun) { Start-Sleep -Seconds ([int]$wait) }
}

function Invoke-Main {
  Wait-UntilCentral6am
  $key = Join-Path $env:USERPROFILE '.ssh\id_ed25519'
  $remote = 'powershell -NoProfile -ExecutionPolicy Bypass -File C:\local-llm\scripts\service\daily-restart.ps1' + $(if ($DryRun) { ' -DryRun' } else { '' })
  if ((Invoke-Native 'ssh.exe' @('-i', $key, '-o', 'ConnectTimeout=15', '-o', 'BatchMode=yes', "$User@$HostName", $remote)) -ne 0) { throw 'remote daily-restart failed' }
}

# ---- run block (inline by design: every scripts/<area>/<verb>.ps1 carries the same ~20 lines) ----
function Write-Log([string]$Message) {
  $line = '{0} {1}' -f (Get-Date -Format 'HH:mm:ss'), $Message
  Write-Host $line
  if ($script:LogFile) { Add-Content -LiteralPath $script:LogFile -Value $line -Encoding UTF8 }
}
function Start-LogFile {
  $dir = Join-Path $Root '.tmp'
  if (Test-Path -LiteralPath $dir) { $script:LogFile = Join-Path $dir ('{0}-{1}.log' -f $ScriptName, (Get-Date -Format 'yyyyMMdd-HHmmss')) }
}
function Complete-Run([int]$Code, [string]$Reason) {
  if ($Reason) { Write-Log "STOPPED: $Reason" }
  $final = if ($Code -eq 0) { 'OK' } else { "FAILED (exit $Code)" }
  Write-Log ($final + $(if ($script:LogFile) { " log: $script:LogFile" } else { '' }))
  exit $Code
}
function Invoke-Native([string]$Exe, [string[]]$ArgList) {
  Write-Log "> $Exe $($ArgList -join ' ')"
  $prev = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
  try { & $Exe @ArgList 2>&1 | ForEach-Object { Write-Log "  $_" }; return [int]$LASTEXITCODE } finally { $ErrorActionPreference = $prev }
}
$script:LogFile = $null
Start-LogFile
try { Invoke-Main } catch { Complete-Run 2 $_.Exception.Message }
Complete-Run 0
