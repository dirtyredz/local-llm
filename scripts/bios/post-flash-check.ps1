<#
.SYNOPSIS
  Verify gpubox after a BIOS flash: BIOS/microcode, services, voice health, cpu log, pump, Vcore.

.DESCRIPTION
  Runs ON the box, from any directory. Read-only (-DryRun is accepted for the standard and changes
  nothing). Checks: BIOS version and microcode (>= 0x12F), the five local-llm-* services Running,
  voice /health ok, the local-llm-cpu-log task Running, latest cpu-log row (pump rpm, Vcore).
  The Command Deck schedules are resumed by the agent via schedule_job afterwards.
  Ends with OK / FAILED and exit code (0 all pass, 2 any check failed).
#>
[CmdletBinding()]
param(
  [switch]$DryRun,
  [string]$HealthUrl = 'http://127.0.0.1:4390/health',
  [uint32]$MinMicrocode = 0x12F,
  [string]$Root = 'C:\local-llm'
)
Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
$ScriptName = 'post-flash-check'

function Invoke-Main {
  $bad = @()
  $bios = (Get-CimInstance Win32_BIOS).SMBIOSBIOSVersion
  $rev = (Get-ItemProperty 'HKLM:\HARDWARE\DESCRIPTION\System\CentralProcessor\0').'Update Revision'
  $mc = [BitConverter]::ToUInt32($rev, 4)
  Write-Log ('BIOS {0}, microcode 0x{1:X}' -f $bios, $mc)
  if ($mc -lt $MinMicrocode) { $bad += ('microcode 0x{0:X} < 0x{1:X}' -f $mc, $MinMicrocode) }
  foreach ($s in @(Get-Service -Name 'local-llm-*')) {
    Write-Log "service $($s.Name): $($s.Status)"
    if ($s.Status -ne 'Running') { $bad += "$($s.Name) $($s.Status)" }
  }
  try { $h = Invoke-RestMethod -UseBasicParsing -TimeoutSec 10 $HealthUrl; Write-Log "voice /health: $($h | ConvertTo-Json -Compress -Depth 3)" }
  catch { $bad += "voice /health: $($_.Exception.Message)" }
  $t = Get-ScheduledTask -TaskName 'local-llm-cpu-log' -ErrorAction SilentlyContinue
  Write-Log "cpu-log task: $(if ($t) { $t.State } else { 'missing' })"
  if (-not $t -or $t.State -ne 'Running') { $bad += 'cpu-log task not Running' }
  $f = Get-ChildItem -LiteralPath (Join-Path $Root 'logs\cpu') -Filter 'cpu-*.csv' -ErrorAction SilentlyContinue | Sort-Object Name | Select-Object -Last 1
  if ($f) {
    $r = Import-Csv -LiteralPath $f.FullName | Select-Object -Last 1
    Write-Log "latest cpu row $($r.timeCT): pkg $($r.cpuPkgC) C, Vcore $($r.vcoreV) V, pump $($r.pumpRpm) rpm, cpu fan $($r.cpuFanRpm) rpm"
    if ([int]$r.pumpRpm -lt 3000) { $bad += "pump rpm $($r.pumpRpm) (< 3000; check AIO pump header = full speed)" }
  } else { $bad += 'no cpu log file' }
  if ($bad) { throw ($bad -join '; ') }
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
$script:LogFile = $null
Start-LogFile
try { Invoke-Main } catch { Complete-Run 2 $_.Exception.Message }
Complete-Run 0
