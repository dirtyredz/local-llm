<#
.SYNOPSIS
  Roll back scripts\service\install.ps1: stop and remove the local-llm-{voice,livekit,llm,tts,stt} services.

.DESCRIPTION
  Runs ON the box (admin), from any directory. Stops the selected services (-Service, default all:
  voice, LiveKit, LLM, TTS, then STT), deletes them and removes their WinSW copies and XML from bin\winsw\. Logs under logs\service\
  and the downloaded WinSW in downloads\winsw\ are kept. With -StartManual it then brings the
  stack back the pre-service way: start.ps1 -Background for STT, TTS and the LLM (in that order),
  which does not survive a reboot.
  Ends with OK / FAILED and exit code (0 ok, 2 failed).

.PARAMETER Service
  Services to remove: any of voice, livekit, llm, tts, stt (default all). LiveKit alone:
  -Service livekit (then scripts\network\lan-rule.ps1 -Remove for its two firewall rules, see README).
.PARAMETER StartManual
  After removal, start the three model servers manually (hidden, as before S3); not LiveKit.
.PARAMETER DryRun
  Change nothing; print what would be stopped, deleted and started.
#>
[CmdletBinding()]
param(
  [ValidateSet('voice', 'livekit', 'llm', 'tts', 'stt')][string[]]$Service = @('voice', 'livekit', 'llm', 'tts', 'stt'),
  [switch]$StartManual,
  [switch]$DryRun,
  [string]$Root = 'C:\local-llm'
)
Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
$ScriptName = 'service-uninstall'

function Invoke-Main {
  Write-Log "Uninstall local-llm services ($(if ($DryRun) { 'dry run' } else { 'execute' }))"
  foreach ($id in @('voice', 'livekit', 'llm', 'tts', 'stt') | Where-Object { $Service -contains $_ }) {
    $name = "local-llm-$id"
    $svc = Get-Service -Name $name -ErrorAction SilentlyContinue
    if (-not $svc) { Write-Log "$name not installed"; continue }
    if ($DryRun) { Write-Log "DRY RUN: would stop and delete $name ($($svc.Status))"; continue }
    if ($svc.Status -ne 'Stopped') { Stop-Service -Name $name -Force; Write-Log "stopped $name" }
    if ((Invoke-Native 'sc.exe' @('delete', $name)) -ne 0) { throw "sc delete $name failed" }
    foreach ($ext in 'exe', 'xml') {
      $f = Join-Path $Root "bin\winsw\$name.$ext"
      if (Test-Path -LiteralPath $f) { Remove-Item -LiteralPath $f -Force }
    }
    Write-Log "removed $name"
  }
  if (-not $StartManual) { Write-Log 'services removed; nothing started (use -StartManual for the hidden manual launch)'; return }
  $manual = @(
    @('scripts\voice\stt\start.ps1', @{}),
    @('scripts\voice\tts\start.ps1', @{}),
    @('scripts\serving\start.ps1', @{ ListenAddress = '0.0.0.0' })
  )
  foreach ($m in $manual) {
    $script = Join-Path $Root $m[0]; $flags = $m[1]
    if ($DryRun) { Write-Log "DRY RUN: would run $script -Background"; continue }
    & $script -Background @flags -Root $Root
    if ($LASTEXITCODE -ne 0) { throw "$($m[0]) -Background failed with $LASTEXITCODE" }
    Write-Log "manual start: $($m[0]) ready"
  }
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
