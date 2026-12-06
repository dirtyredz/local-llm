<#
.SYNOPSIS
  Prepare the LLM box: create C:\local-llm\ folders, snapshot the host, keep sleep/hibernate off.

.DESCRIPTION
  Runs ON the box (gpubox-os), from any directory. Creates the project folders, writes a
  host snapshot (OS, GPU/driver, RAM, disk, power settings, Wi-Fi power) to state\, then checks:
    - AC sleep, hibernate and hybrid-sleep timeouts are 0 (never) and hibernation is unavailable;
    - the power plan's Wi-Fi "Power Saving Mode" is Maximum Performance (when the plan exposes it);
    - the Wi-Fi adapter may not be turned off to save power.
  Drift is corrected toward "off" (never toward sleep). The adapter setting is the Device Manager
  "Allow the computer to turn off this device" box (WMI MSPower_DeviceEnable); changing it does not
  restart the adapter, so the SSH session stays up.
  Logs to C:\local-llm\logs\ once that folder exists. Ends with OK / FAILED and exit code
  (0 ok, 2 failed).

.PARAMETER DryRun
  Change nothing; report what would be created or corrected.
#>
[CmdletBinding()]
param(
  [switch]$DryRun,
  [string]$Root = 'C:\local-llm'
)
Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
$ScriptName = 'host-prepare'
$Folders = 'bin', 'downloads', 'models', 'config', 'logs', 'scripts', 'tmp', 'state'
$SleepSettings = 'STANDBYIDLE', 'HIBERNATEIDLE', 'HYBRIDSLEEP'
$WifiSubgroup = '19cad1e3-a84d-4d74-b26b-6c1a8a2bdad3'
$WifiSetting = '12bbebe6-58d6-4636-95bb-3217ef867c1a'

function Get-AcIndex([string]$Subgroup, [string]$Setting) {
  $ErrorActionPreference = 'Continue'   # powercfg writes "does not exist" to stderr; 5.1 would throw on it
  $text = (& powercfg.exe /q SCHEME_CURRENT $Subgroup $Setting 2>&1) -join "`n"
  if ($LASTEXITCODE -ne 0) { return $null }
  if ($text -match 'Current AC Power Setting Index:\s*0x([0-9a-fA-F]+)') { return [Convert]::ToInt32($Matches[1], 16) }
  return $null
}

function Set-AcIndexZero([string]$Subgroup, [string]$Setting) {
  if ($DryRun) { Write-Log "DRY RUN: would set $Subgroup/$Setting AC index to 0"; return }
  if ((Invoke-Native 'powercfg.exe' @('/setacvalueindex', 'SCHEME_CURRENT', $Subgroup, $Setting, '0')) -ne 0) { throw "powercfg could not set $Setting" }
  if ((Invoke-Native 'powercfg.exe' @('/setactive', 'SCHEME_CURRENT')) -ne 0) { throw 'powercfg /setactive failed' }
}

function Write-Snapshot {
  $os = Get-CimInstance Win32_OperatingSystem
  $lines = @("snapshot $(Get-Date -Format o)", "os: $($os.Caption) $($os.Version) build $($os.BuildNumber)",
    "cpu: $((Get-CimInstance Win32_Processor).Name)",
    ('ram: {0:N1} GB' -f ((Get-CimInstance Win32_ComputerSystem).TotalPhysicalMemory / 1GB)),
    ('disk C: free {0:N1} GB' -f ((Get-PSDrive C).Free / 1GB)))
  $lines += & nvidia-smi.exe --query-gpu=name,driver_version,memory.total,memory.used --format=csv 2>&1
  $lines += & powercfg.exe /getactivescheme 2>&1
  $lines += & powercfg.exe /a 2>&1
  $lines += & powercfg.exe /q SCHEME_CURRENT SUB_SLEEP 2>&1 | Select-String 'GUID Alias|Current AC|Current DC' | ForEach-Object { $_.Line }
  $lines += Get-NetAdapter -Physical | Where-Object { $_.NdisPhysicalMedium -eq 9 } |
    ForEach-Object { "wifi adapter $($_.Name): $($_.InterfaceDescription) $($_.LinkSpeed) $($_.Status)" }
  $lines | ForEach-Object { Write-Log "  $_" }
  if (-not $DryRun) { $lines | Set-Content -LiteralPath (Join-Path $Root "state\host-snapshot-$(Get-Date -Format yyyyMMdd-HHmmss).txt") -Encoding UTF8 }
}

function Invoke-Main {
  Write-Log "Prepare $Root ($(if ($DryRun) { 'dry run' } else { 'execute' }))"
  foreach ($f in $Folders) {
    $p = Join-Path $Root $f
    if (Test-Path -LiteralPath $p) { continue }
    if ($DryRun) { Write-Log "DRY RUN: would create $p" } else { New-Item -ItemType Directory -Path $p -Force | Out-Null; Write-Log "created $p" }
  }
  if (-not $DryRun -and -not $script:LogFile) { Start-LogFile }
  Write-Snapshot

  foreach ($s in $SleepSettings) {
    $v = Get-AcIndex 'SUB_SLEEP' $s
    if ($null -eq $v) { throw "cannot read power setting $s" }
    if ($v -eq 0) { Write-Log "power ${s} (AC) = 0: off" } else { Write-Log "DRIFT: power ${s} (AC) = $v"; Set-AcIndexZero 'SUB_SLEEP' $s }
  }
  $avail = (& powercfg.exe /a 2>&1) -join "`n"
  if ($avail -match 'Hibernation has not been enabled|Hibernation is not available') { Write-Log 'hibernation: not available (off)' }
  elseif ($DryRun) { Write-Log 'DRIFT: hibernation available; DRY RUN: would run powercfg /hibernate off' }
  elseif ((Invoke-Native 'powercfg.exe' @('/hibernate', 'off')) -ne 0) { throw 'powercfg /hibernate off failed' }

  $wifi = Get-AcIndex $WifiSubgroup $WifiSetting
  if ($null -eq $wifi) { Write-Log 'wifi plan Power Saving Mode: not exposed by this plan (Windows default is Maximum Performance on AC)' }
  elseif ($wifi -eq 0) { Write-Log 'wifi plan Power Saving Mode (AC) = Maximum Performance' }
  else { Write-Log "DRIFT: wifi plan Power Saving Mode (AC) = $wifi"; Set-AcIndexZero $WifiSubgroup $WifiSetting }

  # "Allow the computer to turn off this device to save power" (Device Manager) = root\wmi MSPower_DeviceEnable.
  foreach ($a in (Get-NetAdapter -Physical | Where-Object { $_.NdisPhysicalMedium -eq 9 })) {
    $pe = Get-CimInstance -Namespace root\wmi -ClassName MSPower_DeviceEnable | Where-Object { $_.InstanceName -like "$($a.PnPDeviceID)*" }
    if (-not $pe) { Write-Log "wifi adapter $($a.Name): no power-off control exposed"; continue }
    if (-not $pe.Enable) { Write-Log "wifi adapter $($a.Name): power-off not allowed"; continue }
    if ($DryRun) { Write-Log "DRIFT: wifi adapter $($a.Name) may be turned off to save power; DRY RUN: would disallow"; continue }
    $pe | Set-CimInstance -Property @{ Enable = $false }
    Write-Log "wifi adapter $($a.Name): power-off disallowed"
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
