<#
.SYNOPSIS
  Start (or stop) the text-to-speech service on port 8082 from C:\local-llm\tts, foreground or hidden.

.DESCRIPTION
  Runs ON the box, from any directory. Working directory, TEMP/TMP, HF_HOME, TORCH_HOME and every
  cache path are pointed inside C:\local-llm\tts before launch; Hugging Face is put offline (models
  come from tts\models, fetched by install.ps1). server.py loads ONE engine (xtts or f5) on CUDA,
  prepares each voice under C:\local-llm\voices\<id>\ref.wav (+ ref.txt), warms up, then serves
  POST /v1/audio/speech (raw PCM s16le mono, rate in X-Sample-Rate) and GET /health.
  Foreground (default): the server runs in this console until stopped (Ctrl+C); output goes to the
  console and tts\logs\tts-start-<stamp>.log.
  -Background: relaunches this script in foreground mode as a hidden, session-independent process
  (WMI Win32_Process.Create, survives the SSH session), waits for /health 200, and ends.
  -Stop: stops a running server (python processes running scripts\voice\tts\server.py).
  Exit codes: 0 ok, 1 prerequisite missing, 2 failed.

.PARAMETER Engine
  xtts (XTTS-v2, default) or f5 (F5-TTS). Only one runs at a time (shared 16 GB VRAM).
.PARAMETER MaxSecPerChar
  xtts only: runaway cap, a stream is stopped after 0.6 s + this x text length seconds, with a 40 ms fade (0 = off, the default).
.PARAMETER Checkpoint
  xtts only: a fine-tune run folder (or best_model*.pth) loaded instead of the stock weights; pair with -Port
  (e.g. 8083) to test beside the live service. Default: stock model.
.PARAMETER DryRun
  Validate paths and print the command; launch or stop nothing.
#>
[CmdletBinding()]
param(
  [ValidateSet('xtts', 'f5')][string]$Engine = 'xtts',
  [int]$Port = 8082,
  [string]$Checkpoint = '',
  [double]$MaxSecPerChar = 0,
  [string]$ListenAddress = '0.0.0.0',
  [double]$KeepWarmS = 15,
  [switch]$KeepWarmFull,
  [switch]$Background,
  [switch]$Stop,
  [int]$ReadyTimeoutSec = 300,
  [switch]$DryRun,
  [string]$Root = 'C:\local-llm'
)
Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
$ScriptName = 'tts-start'
$Tts = Join-Path $Root 'tts'
$Voices = Join-Path $Root 'voices'

function Get-ServerProcess {
  @(Get-CimInstance Win32_Process -Filter "Name='python.exe'" | Where-Object { $_.CommandLine -like '*scripts\voice\tts\server.py*' })
}

function Set-TtsEnvironment {
  foreach ($d in 'tmp', 'hf', 'cache\xdg', 'cache\torch', 'cache\cuda', 'cache\numba', 'cache\mpl', 'logs') { New-Item -ItemType Directory -Force -Path (Join-Path $Tts $d) | Out-Null }
  $env:TEMP = Join-Path $Tts 'tmp'; $env:TMP = $env:TEMP
  $env:HF_HOME = Join-Path $Tts 'hf'; $env:HF_HUB_OFFLINE = '1'; $env:HF_HUB_DISABLE_TELEMETRY = '1'
  $env:TORCH_HOME = Join-Path $Tts 'cache\torch'
  $env:XDG_CACHE_HOME = Join-Path $Tts 'cache\xdg'; $env:XDG_DATA_HOME = $env:XDG_CACHE_HOME; $env:XDG_CONFIG_HOME = $env:XDG_CACHE_HOME
  $env:CUDA_CACHE_PATH = Join-Path $Tts 'cache\cuda'
  $env:NUMBA_CACHE_DIR = Join-Path $Tts 'cache\numba'
  $env:MPLCONFIGDIR = Join-Path $Tts 'cache\mpl'
  $env:COQUI_TOS_AGREED = '1'   # XTTS-v2 is under the Coqui Public Model License (non-commercial); see README
  $env:PYTHONUNBUFFERED = '1'
  Set-Location -LiteralPath $Tts
  [Environment]::CurrentDirectory = $Tts
}

function Start-Hidden {
  $cmd = 'powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "{0}" -Engine {1} -Port {2} -ListenAddress "{3}" -Root "{4}" -KeepWarmS {5}{6}{7}{8}' -f `
    $PSCommandPath, $Engine, $Port, $ListenAddress, $Root, $KeepWarmS, $(if ($KeepWarmFull) { ' -KeepWarmFull' } else { '' }),
    $(if ($Checkpoint) { " -Checkpoint `"$Checkpoint`"" } else { '' }),
    $(if ($MaxSecPerChar -gt 0) { " -MaxSecPerChar $($MaxSecPerChar.ToString([Globalization.CultureInfo]::InvariantCulture))" } else { '' })
  if ($DryRun) { Write-Log "DRY RUN: would launch hidden: $cmd"; return }
  $r = Invoke-CimMethod -ClassName Win32_Process -MethodName Create -Arguments @{ CommandLine = $cmd; CurrentDirectory = $Tts }
  if ($r.ReturnValue -ne 0) { throw "Win32_Process.Create returned $($r.ReturnValue)" }
  Write-Log "launched hidden launcher pid $($r.ProcessId); waiting for http://127.0.0.1:$Port/health"
  $deadline = (Get-Date).AddSeconds($ReadyTimeoutSec)
  while ((Get-Date) -lt $deadline) {
    Start-Sleep -Seconds 3
    try { if ((Invoke-WebRequest -UseBasicParsing -TimeoutSec 5 "http://127.0.0.1:$Port/health").StatusCode -eq 200) { break } } catch { }
    if (-not (Get-Process -Id $r.ProcessId -ErrorAction SilentlyContinue)) { throw 'server exited during load; see the newest tts\logs\tts-start-*.log' }
  }
  if ((Get-Date) -ge $deadline) { throw "not ready after $ReadyTimeoutSec s" }
  Write-Log "ready: TTS $Engine on $ListenAddress`:$Port (pids $((Get-ServerProcess | ForEach-Object { $_.ProcessId }) -join ',')). Stop: scripts\voice\tts\start.ps1 -Stop"
}

function Invoke-Main {
  if ($Stop) {
    $procs = @(Get-ServerProcess)
    Write-Log "Stop TTS: $($procs.Count) server process(es) $(if ($DryRun) { '(dry run)' })"
    foreach ($p in $procs) { if ($DryRun) { Write-Log "DRY RUN: would stop pid $($p.ProcessId)" } else { Stop-Process -Id $p.ProcessId -Force -ErrorAction SilentlyContinue; Write-Log "stopped pid $($p.ProcessId)" } }
    return
  }
  $py = Join-Path $Tts "venv-$Engine\Scripts\python.exe"
  $server = Join-Path $PSScriptRoot 'server.py'
  foreach ($f in $py, $server, (Join-Path $PSScriptRoot "engines\$Engine.py"), (Join-Path $Tts 'models')) {
    if (-not (Test-Path -LiteralPath $f)) { Complete-Run 1 "missing $f (run scripts\voice\tts\install.ps1 -Engine $Engine)" }
  }
  if (-not (Get-ChildItem -LiteralPath $Voices -Filter ref.wav -Recurse -ErrorAction SilentlyContinue)) { Complete-Run 1 "no voice under $Voices (expected <id>\ref.wav + ref.txt)" }
  if (Get-NetTCPConnection -State Listen -LocalPort $Port -ErrorAction SilentlyContinue) { Complete-Run 1 "port $Port is already in use (running? scripts\voice\tts\start.ps1 -Stop)" }
  Write-Log "Start TTS $Engine on $ListenAddress`:$Port ($(if ($DryRun) { 'dry run' } elseif ($Background) { 'background' } else { 'foreground' }))"
  if ($Background) { Start-Hidden; return }
  $argList = @('-I', $server, '--engine', $Engine, '--model-dir', (Join-Path $Tts 'models'), '--voices-dir', $Voices,
    '--host', $ListenAddress, '--port', "$Port", '--keep-warm-s', "$KeepWarmS")
  if ($KeepWarmFull) { $argList += '--keep-warm-full' }
  if ($Checkpoint) { $argList += @('--checkpoint', $Checkpoint) }
  if ($MaxSecPerChar -gt 0) { $argList += @('--max-sec-per-char', $MaxSecPerChar.ToString([Globalization.CultureInfo]::InvariantCulture)) }
  if ($DryRun) { Write-Log "DRY RUN: would run in $Tts`: $py $($argList -join ' ')"; return }
  Set-TtsEnvironment
  $code = Invoke-Native $py $argList
  if ($code -ne 0) { Complete-Run 2 "server exited with $code" }
}

# ---- run block (inline by design: every scripts/<area>/<verb>.ps1 carries the same ~20 lines) ----
function Write-Log([string]$Message) {
  $line = '{0} {1}' -f (Get-Date -Format 'HH:mm:ss'), $Message
  Write-Host $line
  if ($script:LogFile) { Add-Content -LiteralPath $script:LogFile -Value $line -Encoding UTF8 }
}
function Start-LogFile {
  $dir = Join-Path $Root 'tts\logs'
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
