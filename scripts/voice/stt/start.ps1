<#
.SYNOPSIS
  Start (or stop) the speech-to-text service on port 8081 from C:\local-llm\stt, foreground or hidden.

.DESCRIPTION
  Runs ON the box, from any directory. Working directory, TEMP/TMP, HF_HOME and every cache path are
  pointed inside C:\local-llm\stt before launch; Hugging Face is put offline (models come from
  stt\models, fetched by install.ps1). server.py loads one faster-whisper model on CUDA float16 and
  serves WhisperLive's websocket (16 kHz mono PCM s16le in, partial + final segments out),
  POST /v1/audio/transcriptions and GET /health on the same port.
  Foreground (default): the server runs in this console until stopped (Ctrl+C); its output goes to
  the console and logs\stt-start-<stamp>.log.
  -Background: relaunches this script in foreground mode as a hidden, session-independent process
  (WMI Win32_Process.Create, survives the SSH session), waits for /health 200, and ends.
  -Stop: stops a running server (python processes running scripts\voice\stt\server.py).
  Exit codes: 0 ok, 1 prerequisite missing, 2 failed.

.PARAMETER Model
  Model folder name under stt\models (installed by install.ps1).
.PARAMETER SameOutputThreshold
  WhisperLive: how many times an unchanged partial repeats before it is made final (lower = faster
  finals after speech ends, more risk of cutting a slow speaker). Clients can override per session.
.PARAMETER DryRun
  Validate paths and print the command; launch or stop nothing.
#>
[CmdletBinding()]
param(
  [string]$Model = 'large-v3-turbo',
  [int]$Port = 8081,
  [string]$ListenAddress = '0.0.0.0',
  [int]$SameOutputThreshold = 3,
  [switch]$Background,
  [switch]$Stop,
  [int]$ReadyTimeoutSec = 180,
  [switch]$DryRun,
  [string]$Root = 'C:\local-llm'
)
Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
$ScriptName = 'stt-start'
$Stt = Join-Path $Root 'stt'

function Get-ServerProcess {
  @(Get-CimInstance Win32_Process -Filter "Name='python.exe'" | Where-Object { $_.CommandLine -like '*scripts\voice\stt\server.py*' })
}

function Set-SttEnvironment {
  foreach ($d in 'tmp', 'hf', 'cache\xdg', 'cache\whisper-live', 'logs') { New-Item -ItemType Directory -Force -Path (Join-Path $Stt $d) | Out-Null }
  $env:TEMP = Join-Path $Stt 'tmp'; $env:TMP = $env:TEMP
  $env:HF_HOME = Join-Path $Stt 'hf'; $env:HF_HUB_OFFLINE = '1'; $env:HF_HUB_DISABLE_TELEMETRY = '1'
  $env:XDG_CACHE_HOME = Join-Path $Stt 'cache\xdg'; $env:XDG_DATA_HOME = $env:XDG_CACHE_HOME; $env:XDG_CONFIG_HOME = $env:XDG_CACHE_HOME
  $env:CUDA_CACHE_PATH = Join-Path $Stt 'cache\cuda'
  $env:PYTHONUNBUFFERED = '1'
  Set-Location -LiteralPath $Stt
  [Environment]::CurrentDirectory = $Stt
}

function Start-Hidden {
  $cmd = 'powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "{0}" -Model {1} -Port {2} -ListenAddress "{3}" -SameOutputThreshold {4} -Root "{5}"' -f `
    $PSCommandPath, $Model, $Port, $ListenAddress, $SameOutputThreshold, $Root
  if ($DryRun) { Write-Log "DRY RUN: would launch hidden: $cmd"; return }
  $r = Invoke-CimMethod -ClassName Win32_Process -MethodName Create -Arguments @{ CommandLine = $cmd; CurrentDirectory = $Stt }
  if ($r.ReturnValue -ne 0) { throw "Win32_Process.Create returned $($r.ReturnValue)" }
  Write-Log "launched hidden launcher pid $($r.ProcessId); waiting for http://127.0.0.1:$Port/health"
  $deadline = (Get-Date).AddSeconds($ReadyTimeoutSec)
  while ((Get-Date) -lt $deadline) {
    Start-Sleep -Seconds 3
    try { if ((Invoke-WebRequest -UseBasicParsing -TimeoutSec 5 "http://127.0.0.1:$Port/health").StatusCode -eq 200) { break } } catch { }
    if (-not (Get-Process -Id $r.ProcessId -ErrorAction SilentlyContinue)) { throw 'server exited during load; see the newest stt\logs\stt-start-*.log' }
  }
  if ((Get-Date) -ge $deadline) { throw "not ready after $ReadyTimeoutSec s" }
  Write-Log "ready: STT $Model on $ListenAddress`:$Port (pids $((Get-ServerProcess | ForEach-Object { $_.ProcessId }) -join ',')). Stop: scripts\voice\stt\start.ps1 -Stop"
}

function Invoke-Main {
  if ($Stop) {
    $procs = @(Get-ServerProcess)
    Write-Log "Stop STT: $($procs.Count) server process(es) $(if ($DryRun) { '(dry run)' })"
    foreach ($p in $procs) { if ($DryRun) { Write-Log "DRY RUN: would stop pid $($p.ProcessId)" } else { Stop-Process -Id $p.ProcessId -Force -ErrorAction SilentlyContinue; Write-Log "stopped pid $($p.ProcessId)" } }
    return
  }
  $py = Join-Path $Stt 'venv\Scripts\python.exe'
  $server = Join-Path $PSScriptRoot 'server.py'
  $modelDir = Join-Path $Stt "models\$Model"
  foreach ($f in $py, $server, (Join-Path $modelDir 'model.bin')) {
    if (-not (Test-Path -LiteralPath $f)) { Complete-Run 1 "missing $f (run scripts\voice\stt\install.ps1 -Model $Model)" }
  }
  if (Get-NetTCPConnection -State Listen -LocalPort $Port -ErrorAction SilentlyContinue) { Complete-Run 1 "port $Port is already in use (running? scripts\voice\stt\start.ps1 -Stop)" }
  Write-Log "Start STT $Model on $ListenAddress`:$Port ($(if ($DryRun) { 'dry run' } elseif ($Background) { 'background' } else { 'foreground' }))"
  if ($Background) { Start-Hidden; return }
  $argList = @('-I', $server, '--model-dir', $modelDir, '--host', $ListenAddress, '--port', "$Port",
    '--same-output-threshold', "$SameOutputThreshold", '--cache-dir', (Join-Path $Stt 'cache\whisper-live'))
  if ($DryRun) { Write-Log "DRY RUN: would run in $Stt`: $py $($argList -join ' ')"; return }
  Set-SttEnvironment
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
  $dir = Join-Path $Root 'stt\logs'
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
