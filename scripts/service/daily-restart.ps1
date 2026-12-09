<#
.SYNOPSIS
  Restart the box (daily 6 AM CT job) unless a voice session is active.

.DESCRIPTION
  Runs ON the box (admin/SYSTEM), from any directory. Reads the voice-service /health `sessions`
  count; if it is above 0 it re-checks every 30 s for up to -WaitMinutes, then SKIPS the restart
  (exit 0, logged) rather than cut a call. If the voice service does not answer, there is no call
  to protect and the restart proceeds. Restart = `shutdown /r /t 30` (the five local-llm-*
  services come back by themselves; they are delayed-start, allow ~3 min).
  Ends with OK / FAILED and exit code (0 restarted or skipped, 2 failed).

.PARAMETER WaitMinutes
  How long to wait for an active session to end before skipping (default 10).
.PARAMETER HealthUrl
  Voice-service health URL whose `sessions` count is read (default http://127.0.0.1:4390/health; tests point it at a fake).
.PARAMETER DryRun
  Check sessions and print what would happen; do not restart.
#>
[CmdletBinding()]
param(
  [int]$WaitMinutes = 10,
  [string]$HealthUrl = 'http://127.0.0.1:4390/health',
  [switch]$DryRun,
  [string]$Root = 'C:\local-llm'
)
Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
$ScriptName = 'daily-restart'

function Get-SessionCount {
  try { [int](Invoke-RestMethod -UseBasicParsing -TimeoutSec 5 $HealthUrl).sessions }
  catch { Write-Log "voice /health not answering ($($_.Exception.Message)); treating as 0 sessions"; 0 }
}

function Invoke-Main {
  $deadline = (Get-Date).AddMinutes($WaitMinutes)
  $n = Get-SessionCount
  while ($n -gt 0 -and (Get-Date) -lt $deadline -and -not $DryRun) {
    Write-Log "$n voice session(s) active; waiting 30 s"
    Start-Sleep -Seconds 30
    $n = Get-SessionCount
  }
  if ($n -gt 0) { Write-Log "SKIP restart: $n voice session(s) still active"; return }
  if ($DryRun) { Write-Log 'DRY RUN: no active session; would run shutdown /r /t 30'; return }
  if ((Invoke-Native 'shutdown.exe' @('/r', '/t', '30', '/c', 'local-llm daily restart')) -ne 0) { throw 'shutdown /r failed' }
}

# ---- run block (inline by design: every scripts/<area>/<verb>.ps1 carries the same ~20 lines) ----
function Write-Log([string]$Message) {
  $line = '{0} {1}' -f (Get-Date -Format 'HH:mm:ss'), $Message
  Write-Host $line
  if ($script:LogFile) { Add-Content -LiteralPath $script:LogFile -Value $line -Encoding UTF8 }
}
function Start-LogFile {
  $dir = Join-Path $Root 'logs'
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
