<#
.SYNOPSIS
  ON the box: compare llama-server --parallel 1/2/4 for voice-like latency under background load.
.DESCRIPTION
  Refuses unless voice /health shows 0 sessions. Stops local-llm-llm (GPU share), runs a throwaway
  llama-server per slot count on 127.0.0.1:8090 (start.ps1 -Background, same flags, ctx 32768 total),
  runs slots_bench.py, stops it, and ALWAYS restarts local-llm-llm and checks voice /health.
  Results: logs\benchmark\slots-<stamp>\results.jsonl. Ends OK / FAILED (exit N). -DryRun prints the plan.
#>
[CmdletBinding()]
param([int[]]$Slots = @(1, 2, 4), [int]$Context = 32768, [switch]$DryRun, [string]$Root = 'C:\local-llm')
Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
$ScriptName = 'slots-bench'
$Service = 'local-llm-llm'
$py = Join-Path $Root 'stt\venv\Scripts\python.exe'

function Test-LlmHealthy([int]$Port, [int]$Sec) {
  $end = (Get-Date).AddSeconds($Sec)
  while ((Get-Date) -lt $end) {
    try { if ((Invoke-WebRequest -UseBasicParsing -TimeoutSec 5 "http://127.0.0.1:$Port/health").StatusCode -eq 200) { return $true } } catch { }
    Start-Sleep -Seconds 3
  }
  return $false
}

function Invoke-Main {
  $h = Invoke-RestMethod http://127.0.0.1:4390/health
  if ($h.sessions -gt 0) { Complete-Run 1 "voice sessions=$($h.sessions); not now" }
  $out = Join-Path $Root "logs\benchmark\slots-$(Get-Date -Format yyyyMMdd-HHmmss)"
  if ($DryRun) { Write-Log "DRY RUN: slots $($Slots -join ',') ctx $Context out $out; would stop $Service and restart it"; return }
  New-Item -ItemType Directory -Force -Path $out | Out-Null
  $jsonl = Join-Path $out 'results.jsonl'
  $stopped = $false
  try {
    Stop-Service $Service; $stopped = $true; Write-Log "stopped $Service $(Get-Date -Format HH:mm:ss)"
    Start-Sleep -Seconds 3
    foreach ($n in $Slots) {
      Write-Log "slots=${n}: starting llama-server on 8090"
      $null = & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $Root 'scripts\serving\start.ps1') -Background -Port 8090 -ListenAddress 127.0.0.1 -Context $Context -Parallel $n -Root $Root
      $p = Get-Process llama-server -ErrorAction SilentlyContinue | Where-Object { $_.Path -like "$Root\bin\*" } | Select-Object -First 1
      if (-not $p) { Write-Log "  did not start (likely VRAM)"; continue }
      try {
        $card = (& nvidia-smi --query-gpu=memory.used --format=csv,noheader,nounits) | Select-Object -First 1
        Write-Log "  card MiB after load (STT+TTS resident): $card"
        Add-Content -LiteralPath $jsonl -Value (@{ label = "np$n"; scenario = 'vram'; card_mib = [int]$card } | ConvertTo-Json -Compress)
        & $py (Join-Path $Root 'scripts\benchmark\slots_bench.py') 8090 "np$n" $jsonl 2>&1 | ForEach-Object { Write-Log "  $_" }
      } catch { Write-Log "  failed: $($_.Exception.Message)" } finally {
        Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue; Start-Sleep -Seconds 4
      }
    }
  } finally {
    if ($stopped) {
      Start-Service $Service
      $ok = Test-LlmHealthy 8080 300
      Write-Log "restarted $Service; llm healthy: $ok at $(Get-Date -Format HH:mm:ss)"
      Start-Sleep -Seconds 10
      try { Write-Log ('voice /health: ' + (Invoke-RestMethod http://127.0.0.1:4390/health | ConvertTo-Json -Compress)) } catch { Write-Log "voice /health failed: $($_.Exception.Message)" }
    }
  }
  Write-Log "results: $jsonl"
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
