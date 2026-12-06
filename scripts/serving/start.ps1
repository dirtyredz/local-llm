<#
.SYNOPSIS
  Start llama-server (Qwen4-35B-A3B, experts partly in RAM) from C:\local-llm, in the foreground or hidden.

.DESCRIPTION
  Runs ON the box, from any directory. Working directory, TEMP/TMP and every cache path the server or
  CUDA could use are pointed inside C:\local-llm before launch. Profile (S1d, coding + voice): thinking
  off, 1 slot, 32k context, model fully resident; NCpuMoe 31 keeps the LLM at ~8.9 GB of the 16 GB card,
  leaving room for STT (8081) and TTS (8082) on the same GPU (sweep: scripts\benchmark\llm-sweep.ps1). Flags are checked against the pinned
  build's --help first; MTP speculative decoding is added only when the build lists draft-mtp.
  Foreground (default): the server runs in this console until stopped (Ctrl+C); the script ends with
  OK / FAILED and the server's exit code.
  -Background: relaunches this same script in foreground mode as a hidden, session-independent
  process (WMI Win32_Process.Create, so it survives the SSH session), waits for /health, and ends.
  Server log: logs\llama-server-<stamp>.log. Stop: Get-Process llama-server | Stop-Process.
  Exit codes: 0 ok, 1 prerequisite missing, 2 failed.

.PARAMETER NCpuMoe
  Layers whose MoE expert weights stay in system RAM (--n-cpu-moe). Lower = more on the GPU.
.PARAMETER MoeCacheMib
  GPU cache (MiB) for the RAM-resident experts (--moe-cache-mib); 0 = off.
.PARAMETER Parallel
  Server slots (-np). Above 1 the slots share one context (--kv-unified).
.PARAMETER ListenAddress
  Comma-separated addresses to bind (llama-server --host). Default loopback only.
.PARAMETER DryRun
  Validate paths and flags and print the command; launch nothing.
#>
[CmdletBinding()]
param(
  [ValidateSet('UD-IQ4_NL', 'UD-IQ3_XXS')][string]$Quant = 'UD-IQ4_NL',
  [int]$NCpuMoe = 31,
  [int]$Context = 32768,
  [int]$MoeCacheMib = 0,
  [int]$Parallel = 1,
  [int]$Port = 8080,
  [string]$ListenAddress = '127.0.0.1',
  [string]$ModelAlias = 'qwen4-35b-a3b',
  [switch]$Background,
  [int]$ReadyTimeoutSec = 300,
  [switch]$DryRun,
  [string]$Root = 'C:\local-llm'
)
Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
$ScriptName = 'serving-start'
$LlamaTag = 'b13024'

function Get-ServerArgs([string]$Server, [string]$Model) {
  $help = (& $Server --help 2>&1 | Out-String)
  foreach ($flag in '--n-cpu-moe', '--flash-attn', '--override-tensor', '--log-file', '--fit', '--alias', '--reasoning', '--load-mode', '--lazy-mode') {
    if ($help -notmatch [regex]::Escape($flag)) { throw "pinned llama-server lacks $flag" }
  }
  # Voice-first profile: thinking off, Qwen's non-thinking sampling, everything resident in process
  # memory (no mmap, no lazy engram reads from disk) so a warm turn never waits on the SSD.
  $a = @('-m', $Model, '--alias', $ModelAlias, '--host', $ListenAddress, '--port', "$Port",
    '-c', "$Context", '-np', "$Parallel", '-ngl', '999', '--n-cpu-moe', "$NCpuMoe", '-fa', 'on', '--fit', 'off',
    '-ot', 'per_layer_token_embd=CPU', '--load-mode', 'none', '--lazy-mode', 'off', '--reasoning', 'off',
    '--temp', '0.7', '--top-p', '0.8', '--top-k', '20', '--min-p', '0.0', '--presence-penalty', '1.5',
    '--log-file', (Join-Path $Root "logs\llama-server-$(Get-Date -Format yyyyMMdd-HHmmss).log"))
  if ($MoeCacheMib -gt 0) {
    if ($help -notmatch '--moe-cache-mib') { throw 'pinned llama-server lacks --moe-cache-mib' }
    $a += @('--moe-cache-mib', "$MoeCacheMib")
  }
  if ($Parallel -gt 1) { $a += '--kv-unified' }
  if ($help -match 'draft-mtp') { $a += @('--spec-type', 'draft-mtp', '--spec-draft-n-max', '2'); Write-Log 'MTP speculative decoding: on (draft-mtp, depth 2)' }
  else { Write-Log 'MTP speculative decoding: off (build does not list draft-mtp)' }
  return , $a
}

function Set-RootedEnvironment {
  foreach ($d in 'tmp', 'state\cuda-cache', 'state\llama-cache', 'state\hf') { New-Item -ItemType Directory -Force -Path (Join-Path $Root $d) | Out-Null }
  $env:TEMP = Join-Path $Root 'tmp'; $env:TMP = $env:TEMP
  $env:CUDA_CACHE_PATH = Join-Path $Root 'state\cuda-cache'
  $env:LLAMA_CACHE = Join-Path $Root 'state\llama-cache'
  $env:HF_HOME = Join-Path $Root 'state\hf'
  Set-Location -LiteralPath $Root
  [Environment]::CurrentDirectory = $Root
}

function Start-Hidden {
  $self = Join-Path $Root 'scripts\serving\start.ps1'
  $cmd = 'powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "{0}" -Quant {1} -NCpuMoe {2} -Context {3} -Port {4} -ListenAddress "{5}" -ModelAlias {6} -Root "{7}" -MoeCacheMib {8} -Parallel {9}' -f `
    $self, $Quant, $NCpuMoe, $Context, $Port, $ListenAddress, $ModelAlias, $Root, $MoeCacheMib, $Parallel
  if ($DryRun) { Write-Log "DRY RUN: would launch hidden: $cmd"; return }
  $r = Invoke-CimMethod -ClassName Win32_Process -MethodName Create -Arguments @{ CommandLine = $cmd; CurrentDirectory = $Root }
  if ($r.ReturnValue -ne 0) { throw "Win32_Process.Create returned $($r.ReturnValue)" }
  Write-Log "launched hidden launcher pid $($r.ProcessId); waiting for http://127.0.0.1:$Port/health (loopback must be in -ListenAddress)"
  $deadline = (Get-Date).AddSeconds($ReadyTimeoutSec)
  while ((Get-Date) -lt $deadline) {
    Start-Sleep -Seconds 5
    try { if ((Invoke-WebRequest -UseBasicParsing -TimeoutSec 5 "http://127.0.0.1:$Port/health").StatusCode -eq 200) { break } } catch { }
    if (-not (Get-Process -Id $r.ProcessId -ErrorAction SilentlyContinue)) { throw 'server exited during load; see the newest logs\llama-server-*.log and logs\serving-start-*.log' }
  }
  if ((Get-Date) -ge $deadline) { throw "not ready after $ReadyTimeoutSec s" }
  $p = Get-Process llama-server -ErrorAction SilentlyContinue | Select-Object -First 1
  Write-Log "ready: llama-server pid $($p.Id) on $ListenAddress`:$Port model $ModelAlias. Stop: Get-Process llama-server | Stop-Process"
}

function Invoke-Main {
  $server = Join-Path $Root "bin\llama-$LlamaTag\llama-server.exe"
  $model = Join-Path $Root "models\Qwen4-35B-A3B\$Quant\Qwen4-35B-A3B-$Quant-00001-of-00002.gguf"
  foreach ($f in $server, $model, ($model -replace '00001-of', '00002-of')) {
    if (-not (Test-Path -LiteralPath $f)) { Complete-Run 1 "missing $f (run scripts\serving\install.ps1 -Quant $Quant)" }
  }
  if (Get-NetTCPConnection -State Listen -LocalPort $Port -ErrorAction SilentlyContinue) { Complete-Run 1 "port $Port is already in use (server running? Get-Process llama-server)" }
  Write-Log "Start $ModelAlias ($Quant) n-cpu-moe=$NCpuMoe moe-cache=$MoeCacheMib MiB ctx=$Context slots=$Parallel on $ListenAddress`:$Port ($(if ($DryRun) { 'dry run' } elseif ($Background) { 'background' } else { 'foreground' }))"
  if ($Background) { Start-Hidden; return }
  $argList = Get-ServerArgs $server $model
  if ($DryRun) { Write-Log "DRY RUN: would run in $Root`: $server $($argList -join ' ')"; return }
  Set-RootedEnvironment
  $code = Invoke-Native $server $argList
  if ($code -ne 0) { Complete-Run 2 "llama-server exited with $code" }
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
