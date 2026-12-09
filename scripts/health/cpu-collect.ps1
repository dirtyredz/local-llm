<#
.SYNOPSIS
  Box side of the CPU thermal-throttle watch: print one JSON line with load, performance and throttle events.

.DESCRIPTION
  Runs ON the box, from any directory (cpu-watch.ps1 copies it to C:\local-llm\scripts\health\ and runs it
  over SSH). Samples '% Processor Utility' (load) and '% Processor Performance' (firmware throttling
  drops it to ~6%) for -Samples seconds, counts Kernel-Processor-Power event 37 ("limited by system
  firmware") in the last -EventMinutes, and takes CPU package temperature and pump rpm from the last
  row of the per-minute CPU log (cpu-log.ps1, logs\cpu\cpu-YYYYMMDD.csv) when that row is under
  -MaxRowAgeMin old (else tempC is null). logFile names that CSV. Changes nothing. Ends with
  OK / FAILED; the JSON line is the last line before it.

.PARAMETER DryRun
  Print what would be sampled; sample nothing.
#>
[CmdletBinding()]
param(
  [int]$Samples = 3,
  [int]$EventMinutes = 3,
  [int]$MaxRowAgeMin = 3,
  [switch]$DryRun,
  [string]$Root = 'C:\local-llm'
)
Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
$ScriptName = 'cpu-collect'
$script:CpuLog = $null

function Get-LastLogRow {
  $file = Get-ChildItem -LiteralPath (Join-Path $Root 'logs\cpu') -Filter "cpu-*.csv" -ErrorAction SilentlyContinue | Sort-Object Name | Select-Object -Last 1
  if (-not $file) { return $null }
  $script:CpuLog = $file.FullName
  $lines = @(Get-Content -LiteralPath $file.FullName -TotalCount 1) + @(Get-Content -LiteralPath $file.FullName -Tail 1)
  $row = $lines | ConvertFrom-Csv | Select-Object -Last 1
  if (-not $row -or ((Get-Date) - [datetime]$row.timeCT).TotalMinutes -gt $MaxRowAgeMin) { return $null }
  $row
}

function Invoke-Main {
  if ($DryRun) { Write-Log "DRY RUN: would sample $Samples x 1 s of load/performance and count event 37 over $EventMinutes min"; return }
  $s = Get-Counter '\Processor Information(_Total)\% Processor Utility', '\Processor Information(_Total)\% Processor Performance' -SampleInterval 1 -MaxSamples $Samples
  $util = $s | ForEach-Object { ($_.CounterSamples | Where-Object Path -like '*utility').CookedValue } | Measure-Object -Average
  $perf = $s | ForEach-Object { ($_.CounterSamples | Where-Object Path -like '*performance').CookedValue } | Measure-Object -Average
  $ev = @(Get-WinEvent -FilterHashtable @{ LogName = 'System'; ProviderName = 'Microsoft-Windows-Kernel-Processor-Power'; Id = 37; StartTime = (Get-Date).AddMinutes(-$EventMinutes) } -ErrorAction SilentlyContinue)
  $row = Get-LastLogRow
  $temp = if ($row -and "$($row.cpuPkgC)" -ne "") { [double]$row.cpuPkgC } else { $null }
  $pump = if ($row -and "$($row.pumpRpm)" -ne "") { [int]$row.pumpRpm } else { $null }
  $firstEv = if ($ev.Count) { ($ev | Sort-Object TimeCreated | Select-Object -First 1).TimeCreated.ToString('o') } else { $null }
  $obj = [ordered]@{ host = $env:COMPUTERNAME; utilPct = [math]::Round($util.Average, 1); perfPct = [math]::Round($perf.Average, 1)
    event37 = $ev.Count; event37First = $firstEv; tempC = $temp; pumpRpm = $pump
    logFile = $script:CpuLog; logAt = $(if ($row) { $row.timeCT } else { $null }); at = (Get-Date).ToString('o') }
  Write-Log ($obj | ConvertTo-Json -Compress)
}

# ---- run block (inline by design: every scripts/<area>/<verb>.ps1 carries the same ~20 lines) ----
function Write-Log([string]$Message) {
  $line = '{0} {1}' -f (Get-Date -Format 'HH:mm:ss'), $Message
  Write-Host $line
  if ($script:LogFile) { Add-Content -LiteralPath $script:LogFile -Value $line -Encoding UTF8 }
}
function Complete-Run([int]$Code, [string]$Reason) {
  if ($Reason) { Write-Log "STOPPED: $Reason" }
  Write-Log $(if ($Code -eq 0) { 'OK' } else { "FAILED (exit $Code)" })
  exit $Code
}
$script:LogFile = $null
try { Invoke-Main } catch { Complete-Run 2 $_.Exception.Message }
Complete-Run 0
