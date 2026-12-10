<#
.SYNOPSIS
  One CSV row per minute of CPU heat, power, fans, throttling and context on the box (logs\cpu).

.DESCRIPTION
  Runs ON the box as SYSTEM (admin: the sensors go through the PawnIO driver), from any directory.
  install-sensors.ps1 registers the startup task `local-llm-cpu-log` that runs it with -Loop.
  Sensors come from LibreHardwareMonitorLib in bin\lhm (CPU package / core max temperature, package
  power, average core clock, Vcore, and the Nuvoton NCT6796D-R fan inputs of the N7 Z790), the rest
  from Windows: '% Processor Performance' and '% Processor Utility' (averaged over the row's
  interval), nvidia-smi (GPU util/power/memory), gpuTop3 (top 3 processes by GPU engine use, `name:pid:pct;...`, blank under 1%), the top 3 processes by CPU over the interval, NEW Kernel-Processor-Power
  event 37 and WHEA-Logger events since the previous row, and whether NZXT CAM / cam_helper run.
  Fan mapping (inferred, confirm physically): Fan #2 = CPU_FAN header (cpuFanRpm), Fan #3 = AIO
  pump header (pumpRpm, ~2700 rpm); every fan input is also in fansRpm (#1/#2/.../#7).
  A sensor that cannot be read leaves its column blank and says why in `note`.
  File: logs\cpu\cpu-YYYYMMDD.csv, time column is box local time (Central). The first row of every
  start is the boot marker (`note` = start, with the boot time). Files older than -RetentionDays
  are deleted every row. A file whose header differs from the current columns is first renamed to
  cpu-YYYYMMDD-oldcols.csv so rows never misalign. Without -Loop it writes one row (note=manual) and exits.
  Ends with OK / FAILED (only reached without -Loop or on a fatal error).

.PARAMETER Loop
  Keep writing a row every -IntervalSec (aligned to the minute) until stopped.
.PARAMETER IntervalSec
  Seconds between rows (default 60).
.PARAMETER RetentionDays
  Delete cpu-*.csv and this script's own logs older than this (default 14).
.PARAMETER DryRun
  Read nothing, write nothing; print what would be logged where.
#>
[CmdletBinding()]
param(
  [switch]$Loop,
  [int]$IntervalSec = 60,
  [int]$RetentionDays = 14,
  [switch]$DryRun,
  [string]$Root = 'C:\local-llm'
)
Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
$ScriptName = 'health-cpu-log'

function Open-Sensors {
  $bin = Join-Path $Root 'bin\lhm'
  Add-Type -TypeDefinition @'
using System; using System.IO; using System.Reflection;
public static class LhmResolve {
  public static string Dir;
  public static void Hook() { AppDomain.CurrentDomain.AssemblyResolve += (s, e) => {
    var p = Path.Combine(Dir, new AssemblyName(e.Name).Name + ".dll");
    return File.Exists(p) ? Assembly.LoadFrom(p) : null; }; }
}
'@
  [LhmResolve]::Dir = $bin; [LhmResolve]::Hook()
  Add-Type -Path (Join-Path $bin 'LibreHardwareMonitorLib.dll')
  $c = New-Object LibreHardwareMonitor.Hardware.Computer
  $c.IsCpuEnabled = $true; $c.IsMotherboardEnabled = $true
  $c.Open()
  $c
}

function Get-SensorValues($Computer) {
  $v = @{}
  foreach ($h in @($Computer.Hardware) + @($Computer.Hardware | ForEach-Object { $_.SubHardware })) {
    $h.Update()
    foreach ($s in $h.Sensors) { if ($null -ne $s.Value) { $v["$($h.HardwareType)|$($s.SensorType)|$($s.Name)"] = [double]$s.Value } }
  }
  $v
}

function Get-TopProcesses($Prev, [double]$Seconds) {
  $now = @{}
  $rows = foreach ($p in Get-Process) {
    try { $cpu = $p.TotalProcessorTime.TotalSeconds } catch { continue }
    $now[$p.Id] = $cpu
    if ($Prev -and $Prev.ContainsKey($p.Id) -and $p.Id -ne 0) { [pscustomobject]@{ Name = $p.ProcessName; Delta = $cpu - $Prev[$p.Id] } }
  }
  $cores = [Environment]::ProcessorCount
  $top = @($rows | Sort-Object Delta -Descending | Select-Object -First 3 | ForEach-Object { '{0} {1:N1}%' -f $_.Name, (100 * $_.Delta / ($Seconds * $cores)) })
  @{ Snapshot = $now; Text = ($top -join '; ') }
}

function Get-GpuTop3 {
  $pct = @{}
  foreach ($e in @(Get-CimInstance Win32_PerfFormattedData_GPUPerformanceCounters_GPUEngine -ErrorAction Stop)) {
    if ($e.Name -match '^pid_(\d+)_') { $id = [int]$Matches[1]; $pct[$id] = [double]$pct[$id] + $e.UtilizationPercentage }
  }
  $top = @($pct.GetEnumerator() | Where-Object { $_.Value -ge 1 } | Sort-Object Value -Descending | Select-Object -First 3 | ForEach-Object {
    $n = (Get-Process -Id $_.Key -ErrorAction SilentlyContinue).ProcessName
    '{0}:{1}:{2:N0}' -f $(if ($n) { $n } else { '?' }), $_.Key, [math]::Min($_.Value, 100) })
  $t = $top -join ';'
  if ($t.Length -gt 120) { $t.Substring(0, 120) } else { $t }
}

function Get-NewEventCount([string]$Provider, [int[]]$Ids, [datetime]$Since) {
  $f = @{ LogName = 'System'; ProviderName = $Provider; StartTime = $Since }
  if ($Ids) { $f.Id = $Ids }
  @(Get-WinEvent -FilterHashtable $f -ErrorAction SilentlyContinue).Count
}

function Get-Round($Values, [string]$Key, [int]$Digits) {
  if ($Values.ContainsKey($Key)) { [math]::Round($Values[$Key], $Digits) } else { $null }
}

function Write-Row($State, [string]$Note) {
  $now = Get-Date
  $notes = @($Note)
  $v = @{}
  if ($State.Computer) { try { $v = Get-SensorValues $State.Computer } catch { $notes += "sensors: $($_.Exception.Message)" } } else { $notes += "sensors: $($State.SensorError)" }
  $clocks = @($v.Keys | Where-Object { $_ -like 'Cpu|Clock|*Core #*' } | ForEach-Object { $v[$_] })
  $fans = @(1..7 | ForEach-Object { $k = "SuperIO|Fan|Fan #$_"; if ($v.ContainsKey($k)) { [math]::Round($v[$k]) } else { '' } })
  $gpu = @('', '', '', '')
  try { $g = (& nvidia-smi.exe --query-gpu=temperature.gpu,utilization.gpu,power.draw,memory.used --format=csv,noheader,nounits | Select-Object -First 1) -split ',\s*'; if ($g.Count -eq 4) { $gpu = $g } } catch { $notes += 'gpu: nvidia-smi failed' }
  $gpuTop = ''
  try { $gpuTop = Get-GpuTop3 } catch { $notes += 'gpuTop3 failed' }
  $top = Get-TopProcesses $State.Procs (($now - $State.ProcsAt).TotalSeconds)
  $row = [ordered]@{
    timeCT = $now.ToString('yyyy-MM-dd HH:mm:ss')
    cpuPkgC = Get-Round $v 'Cpu|Temperature|CPU Package' 1
    coreMaxC = Get-Round $v 'Cpu|Temperature|Core Max' 1
    cpuPkgW = Get-Round $v 'Cpu|Power|CPU Package' 1
    clockAvgMHz = if ($clocks.Count) { [math]::Round(($clocks | Measure-Object -Average).Average) } else { $null }
    vcoreV = Get-Round $v 'Cpu|Voltage|CPU Core' 3
    perfPct = [math]::Round($State.Perf.NextValue(), 1)
    utilPct = [math]::Round($State.Util.NextValue(), 1)
    cpuFanRpm = $fans[1]
    pumpRpm = $fans[2]
    fansRpm = $fans -join '/'
    gpuC = $gpu[0]; gpuUtilPct = $gpu[1]; gpuW = $gpu[2]; gpuMemMiB = $gpu[3]
    top3 = $top.Text
    gpuTop3 = $gpuTop
    ev37 = Get-NewEventCount 'Microsoft-Windows-Kernel-Processor-Power' @(37) $State.LastRow
    whea = Get-NewEventCount 'Microsoft-Windows-WHEA-Logger' $null $State.LastRow
    camProcs = @(Get-Process -Name 'NZXT CAM' -ErrorAction SilentlyContinue).Count
    camHelperProcs = @(Get-Process -Name 'cam_helper' -ErrorAction SilentlyContinue).Count
    note = (@($notes | Where-Object { $_ }) -join '; ')
  }
  if ($null -eq $row.cpuPkgC -and $State.Computer) { $row.note = ($row.note + '; no CPU temperature sensor value').TrimStart('; ') }
  $State.Procs = $top.Snapshot; $State.ProcsAt = $now; $State.LastRow = $now
  $file = Join-Path $State.Dir ('cpu-{0}.csv' -f $now.ToString('yyyyMMdd'))
  $lines = @([pscustomobject]$row | ConvertTo-Csv -NoTypeInformation)
  if (Test-Path -LiteralPath $file) {
    if ((Get-Content -LiteralPath $file -TotalCount 1) -ceq $lines[0]) { $lines = $lines | Select-Object -Skip 1 }
    else {
      $old = $file -replace '\.csv$', '-oldcols.csv'
      for ($i = 2; Test-Path -LiteralPath $old; $i++) { $old = $file -replace '\.csv$', "-oldcols$i.csv" }
      Move-Item -LiteralPath $file -Destination $old
    }
  }
  [IO.File]::AppendAllText($file, (($lines -join "`r`n") + "`r`n"), (New-Object Text.UTF8Encoding($false)))
  $cut = $now.AddDays(-$RetentionDays)
  Get-ChildItem -LiteralPath $State.Dir -Filter 'cpu-*.csv' | Where-Object LastWriteTime -lt $cut | Remove-Item -Force
  Get-ChildItem -LiteralPath (Join-Path $Root 'logs') -Filter "$ScriptName-*.log" | Where-Object LastWriteTime -lt $cut | Remove-Item -Force
  $file
}

function Invoke-Main {
  $dir = Join-Path $Root 'logs\cpu'
  if ($DryRun) { Write-Log "DRY RUN: would $(if ($Loop) { "append a row every $IntervalSec s" } else { 'append one row' }) to $dir\cpu-YYYYMMDD.csv and delete files older than $RetentionDays days"; return }
  New-Item -ItemType Directory -Force -Path $dir | Out-Null
  $boot = (Get-CimInstance Win32_OperatingSystem).LastBootUpTime
  $state = @{ Dir = $dir; Computer = $null; SensorError = ''; Procs = $null; LastRow = $boot
    Perf = New-Object Diagnostics.PerformanceCounter('Processor Information', '% Processor Performance', '_Total')
    Util = New-Object Diagnostics.PerformanceCounter('Processor Information', '% Processor Utility', '_Total') }
  try { $state.Computer = Open-Sensors } catch { $state.SensorError = $_.Exception.Message; Write-Log "WARN: sensors unavailable: $($state.SensorError)" }
  $null = $state.Perf.NextValue(); $null = $state.Util.NextValue()
  $state.Procs = (Get-TopProcesses $null 1).Snapshot; $state.ProcsAt = Get-Date
  Start-Sleep -Seconds 2
  $kind = if ($Loop) { 'start' } else { 'manual' }
  $file = Write-Row $state "$kind (boot $($boot.ToString('yyyy-MM-dd HH:mm:ss')))"
  Write-Log "row written to $file"
  if (-not $Loop) { if ($state.Computer) { $state.Computer.Close() }; return }
  while ($true) {
    $wait = $IntervalSec - ((Get-Date).Second % $IntervalSec)
    Start-Sleep -Seconds $(if ($wait -lt 30) { $wait + $IntervalSec } else { $wait })
    try { $null = Write-Row $state '' } catch { Write-Log "WARN: row failed: $($_.Exception.Message)" }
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
$script:LogFile = $null
Start-LogFile
try { Invoke-Main } catch { Complete-Run 2 $_.Exception.Message }
Complete-Run 0
