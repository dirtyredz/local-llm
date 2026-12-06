<#
.SYNOPSIS
  Lock the GPU's minimum graphics clock (nvidia-smi -lgc) now and at every boot, or undo it.

.DESCRIPTION
  Runs ON the box (admin), from any directory. The RTX 4080 drops to 210 MHz (P8) within seconds
  of idle, which adds ~100-300 ms to the first TTS chunk after a pause; locking the floor at
  -MinMHz removes most of it (README "TTS first audio after idle"). nvidia-smi -lgc needs admin
  (LocalService gets "does not have permission") and is lost on reboot, so this registers a
  startup scheduled task `local-llm-gpu-clock` running as SYSTEM that re-applies it, and applies
  it now. Cost: idle draw ~25 W -> ~50 W.
  -Undo resets the clocks (nvidia-smi -rgc) and removes the task.
  Ends with OK / FAILED and exit code (0 ok, 2 failed).

.PARAMETER MinMHz
  Graphics clock floor (default 1500).
.PARAMETER MaxMHz
  Graphics clock ceiling (default 3165, the card's maximum: boost is unchanged).
.PARAMETER Undo
  Reset to driver-managed clocks and remove the startup task.
.PARAMETER DryRun
  Change nothing; print what would be applied and registered.
#>
[CmdletBinding()]
param(
  [int]$MinMHz = 1500,
  [int]$MaxMHz = 3165,
  [switch]$Undo,
  [switch]$DryRun,
  [string]$Root = 'C:\local-llm'
)
Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
$ScriptName = 'gpu-clock'
$TaskName = 'local-llm-gpu-clock'

function Invoke-Main {
  $smi = (Get-Command nvidia-smi.exe).Source
  $mode = if ($Undo) { 'undo' } else { "lock $MinMHz,$MaxMHz MHz" }
  Write-Log "GPU clock $mode ($(if ($DryRun) { 'dry run' } else { 'execute' }))"
  $task = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
  if ($Undo) {
    if ($DryRun) { Write-Log "DRY RUN: would run nvidia-smi -rgc and remove task $TaskName ($(if ($task) { 'present' } else { 'absent' }))"; return }
    if ((Invoke-Native $smi @('-rgc')) -ne 0) { throw 'nvidia-smi -rgc failed' }
    if ($task) { Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false; Write-Log "removed task $TaskName" }
    return
  }
  $smiArgs = "-lgc $MinMHz,$MaxMHz"
  if ($DryRun) { Write-Log "DRY RUN: would run $smi $smiArgs and register startup task $TaskName (SYSTEM)"; return }
  if ((Invoke-Native $smi @('-lgc', "$MinMHz,$MaxMHz")) -ne 0) { throw 'nvidia-smi -lgc failed' }
  $action = New-ScheduledTaskAction -Execute $smi -Argument $smiArgs
  $trigger = New-ScheduledTaskTrigger -AtStartup
  $principal = New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount -RunLevel Highest
  Register-ScheduledTask -TaskName $TaskName -Action $action -Trigger $trigger -Principal $principal -Force | Out-Null
  Write-Log "registered startup task ${TaskName}: $smi $smiArgs"
  $q = & $smi --query-gpu=clocks.gr,pstate,power.draw --format=csv,noheader
  Write-Log "now: $q"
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
