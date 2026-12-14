<#
.SYNOPSIS
  Prepare gpubox for a BIOS flash: USB stick (FAT32, label BIOS, ROM copied), BitLocker, services.

.DESCRIPTION
  Runs ON the box (admin), from any directory. Refuses unless exactly one USB disk >= 4 GB is
  present; prints its model/size/contents first; refuses (exit 2) if it holds more than -MaxDataMB
  of files (tell Skippy instead). Then: format FAT32 label BIOS, copy + hash-verify the ROM, suspend
  BitLocker on every protected volume (-RebootCount reboots), stop the five local-llm-* services
  (unless -SkipServiceStop, which leaves them running; stop them yourself before shutdown).
  The Command Deck schedules (local-llm-gpubox-daily-restart / -cpu-watch) are paused by the
  agent via schedule_job, not here. -DryRun does everything read-only and prints the plan.
  Ends with OK / FAILED and exit code (0 ok, 2 failed).

.PARAMETER DryRun
  Detect the stick and print what would happen; change nothing.
.PARAMETER Rom
  BIOS ROM to copy (default C:\local-llm\bios\19.02\N7-Z79XT_19.02.ROM).
.PARAMETER MaxDataMB
  Refuse to format a stick holding more than this much data (default 5).
.PARAMETER RebootCount
  BitLocker suspension length in reboots (default 2).
.PARAMETER SkipServiceStop
  Do not stop the local-llm-* services; leave them running. Stop them before shutting down.
#>
[CmdletBinding()]
param(
  [switch]$DryRun,
  [string]$Rom = 'C:\local-llm\bios\19.02\N7-Z79XT_19.02.ROM',
  [int]$MaxDataMB = 5,
  [int]$RebootCount = 2,
  [switch]$SkipServiceStop,
  [string]$Root = 'C:\local-llm'
)
Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
$ScriptName = 'prep-flash'

function Get-UsbDisk {
  $d = @(Get-Disk | Where-Object { $_.BusType -eq 'USB' -and $_.Size -ge 4GB })
  if ($d.Count -ne 1) { throw "expected exactly one USB disk >= 4 GB, found $($d.Count)" }
  $d[0]
}

function Invoke-Main {
  if (-not (Test-Path -LiteralPath $Rom)) { throw "ROM not found: $Rom" }
  $disk = Get-UsbDisk
  Write-Log ('USB disk {0}: {1} {2:N1} GB, {3}' -f $disk.Number, $disk.FriendlyName, ($disk.Size / 1GB), $disk.PartitionStyle)
  $bytes = 0
  foreach ($p in @(Get-Partition -DiskNumber $disk.Number -ErrorAction SilentlyContinue | Where-Object DriveLetter)) {
    Write-Log "  partition $($p.DriveLetter): contents:"
    $files = @(Get-ChildItem -LiteralPath "$($p.DriveLetter):\" -Recurse -Force -File -ErrorAction SilentlyContinue)
    $files | Select-Object -First 20 | ForEach-Object { Write-Log "    $($_.FullName) $($_.Length)" }
    $bytes += [long](($files | Measure-Object Length -Sum).Sum)
  }
  if ($bytes -gt $MaxDataMB * 1MB) { throw ('stick holds {0:N1} MB (> {1} MB); not formatting, report to Skippy' -f ($bytes / 1MB), $MaxDataMB) }

  $prot = @(Get-CimInstance -Namespace root\cimv2\Security\MicrosoftVolumeEncryption -ClassName Win32_EncryptableVolume -ErrorAction SilentlyContinue | Where-Object ProtectionStatus -eq 1)
  $svc = @(Get-Service -Name 'local-llm-*')
  if ($DryRun) {
    Write-Log "DRY RUN: would format disk $($disk.Number) FAT32 label BIOS, copy $(Split-Path $Rom -Leaf)"
    Write-Log "DRY RUN: would suspend BitLocker for $RebootCount reboot(s) on: $(if ($prot) { ($prot | ForEach-Object DriveLetter) -join ', ' } else { '(no protected volume)' })"
    if ($SkipServiceStop) { Write-Log 'DRY RUN: would skip stopping services (-SkipServiceStop)' }
    else { Write-Log "DRY RUN: would stop: $(($svc | ForEach-Object Name) -join ', ')" }
    return
  }
  Clear-Disk -Number $disk.Number -RemoveData -RemoveOEM -Confirm:$false
  if ((Get-Disk -Number $disk.Number).PartitionStyle -eq 'RAW') { Initialize-Disk -Number $disk.Number -PartitionStyle MBR }
  $part = New-Partition -DiskNumber $disk.Number -UseMaximumSize -AssignDriveLetter
  # Format-Volume refuses FAT32 above 32 GB; cap the partition then.
  if ($part.Size -gt 32GB) { Resize-Partition -DiskNumber $disk.Number -PartitionNumber $part.PartitionNumber -Size 32GB }
  Format-Volume -DriveLetter $part.DriveLetter -FileSystem FAT32 -NewFileSystemLabel BIOS -Confirm:$false | Out-Null
  Copy-Item -LiteralPath $Rom -Destination "$($part.DriveLetter):\" -Force
  $src = (Get-FileHash -LiteralPath $Rom).Hash
  $dst = (Get-FileHash -LiteralPath (Join-Path "$($part.DriveLetter):\" (Split-Path $Rom -Leaf))).Hash
  if ($src -ne $dst) { throw 'copied ROM hash differs from source' }
  Write-Log "ROM copied and verified on $($part.DriveLetter):\ (sha256 $dst)"
  foreach ($v in $prot) {
    if ((Invoke-Native 'manage-bde.exe' @('-protectors', '-disable', $v.DriveLetter, '-RebootCount', "$RebootCount")) -ne 0) { throw "BitLocker suspend failed on $($v.DriveLetter)" }
  }
  if ($SkipServiceStop) { Write-Log 'SkipServiceStop: leaving services running' }
  else { $svc | Where-Object Status -eq 'Running' | ForEach-Object { Write-Log "stopping $($_.Name)"; Stop-Service -Name $_.Name -Force } }
  $stopHint = if ($SkipServiceStop) { 'stop the local-llm-* services first, then ' } else { '' }
  Write-Log "READY: ${stopHint}shut down, enter BIOS (F2/Del), Tool > Instant Flash."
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
