<#
.SYNOPSIS
  Install the speech-to-text service (WhisperLive + faster-whisper, CUDA) into C:\local-llm\stt.

.DESCRIPTION
  Runs ON the box, from any directory. Fetches a pinned uv (SHA-256 checked) into stt\bin, lets it
  install a managed CPython 3.12 into stt\python and a venv into stt\venv, installs
  scripts\voice\stt\requirements.txt there, then downloads the faster-whisper CTranslate2 models into
  stt\models\<name>. Every cache uv, pip, Hugging Face or Python could use (UV_CACHE_DIR, HF_HOME,
  TEMP/TMP, XDG dirs) is pointed inside stt\ first. Finishes with server.py --check (CUDA visible).
  Ends with OK / FAILED and exit code (0 ok, 1 prerequisite missing, 2 failed).

.PARAMETER Model
  faster-whisper model names to download (stock names: small, distil-large-v3, large-v3-turbo, ...).
.PARAMETER DryRun
  Download and install nothing; report what is present or would be fetched.
#>
[CmdletBinding()]
param(
  [string[]]$Model = @('small', 'distil-large-v3', 'large-v3-turbo'),
  [switch]$DryRun,
  [string]$Root = 'C:\local-llm'
)
Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
$ScriptName = 'stt-install'
$UvVersion = '0.13.13'
$UvZip = @{ Url = "https://github.com/astral-sh/uv/releases/download/$UvVersion/uv-x86_64-pc-windows-msvc.zip"; Sha = 'b656d0fee47bfac6d2656743c74131b248aaadcfa7359fa0b0c05b07d8ed576a' }
$PythonVersion = '3.12'
$Stt = Join-Path $Root 'stt'

function Set-SttEnvironment {
  foreach ($d in 'bin', 'downloads', 'python', 'cache\uv', 'cache\xdg', 'hf', 'models', 'tmp', 'logs') { New-Item -ItemType Directory -Force -Path (Join-Path $Stt $d) | Out-Null }
  $env:TEMP = Join-Path $Stt 'tmp'; $env:TMP = $env:TEMP
  $env:UV_CACHE_DIR = Join-Path $Stt 'cache\uv'
  $env:UV_PYTHON_INSTALL_DIR = Join-Path $Stt 'python'
  $env:UV_PYTHON_BIN_DIR = Join-Path $Stt 'python\bin'
  $env:UV_PYTHON_PREFERENCE = 'only-managed'
  $env:UV_NO_CONFIG = '1'
  $env:XDG_CACHE_HOME = Join-Path $Stt 'cache\xdg'; $env:XDG_DATA_HOME = $env:XDG_CACHE_HOME; $env:XDG_CONFIG_HOME = $env:XDG_CACHE_HOME
  $env:HF_HOME = Join-Path $Stt 'hf'; $env:HF_HUB_DISABLE_TELEMETRY = '1'
  $env:PIP_CACHE_DIR = Join-Path $Stt 'cache\pip'
  Set-Location -LiteralPath $Stt
  [Environment]::CurrentDirectory = $Stt
}

function Install-Uv([string]$UvExe) {
  if (Test-Path -LiteralPath $UvExe) { Write-Log "uv present: $UvExe"; return }
  $zip = Join-Path $Stt "downloads\uv-$UvVersion.zip"
  if ($DryRun) { Write-Log "DRY RUN: would download $($UvZip.Url) -> $zip and extract to $(Split-Path -Parent $UvExe)"; return }
  if ((Invoke-Native 'curl.exe' @('-L', '-sS', '--fail', '--retry', '5', '-o', $zip, $UvZip.Url)) -ne 0) { throw "uv download failed" }
  if ((Get-FileHash -LiteralPath $zip -Algorithm SHA256).Hash.ToLower() -ne $UvZip.Sha) { throw "SHA-256 mismatch: $zip" }
  New-Item -ItemType Directory -Force -Path (Split-Path -Parent $UvExe) | Out-Null
  if ((Invoke-Native 'tar.exe' @('-xf', $zip, '-C', (Split-Path -Parent $UvExe))) -ne 0) { throw "extract failed: $zip" }
  if (-not (Test-Path -LiteralPath $UvExe)) { throw "uv.exe missing after extract: $UvExe" }
}

function Invoke-Main {
  Write-Log "Install STT (uv $UvVersion, Python $PythonVersion, models $($Model -join ',')) into $Stt ($(if ($DryRun) { 'dry run' } else { 'execute' }))"
  if (-not (Test-Path -LiteralPath $Root)) { Complete-Run 1 "$Root missing (run scripts\host\prepare.ps1 first)" }
  foreach ($t in 'curl.exe', 'tar.exe') { if (-not (Get-Command $t -ErrorAction SilentlyContinue)) { Complete-Run 1 "$t not found" } }
  $requirements = Join-Path $PSScriptRoot 'requirements.txt'
  $server = Join-Path $PSScriptRoot 'server.py'
  foreach ($f in $requirements, $server) { if (-not (Test-Path -LiteralPath $f)) { Complete-Run 1 "missing $f (copy the whole scripts\voice\stt folder)" } }
  Write-Log ('disk C: free {0:N1} GB' -f ((Get-PSDrive C).Free / 1GB))
  if ($DryRun) {
    Write-Log "DRY RUN: would create $Stt\{bin,downloads,python,cache,hf,models,tmp,logs} and point TEMP/UV_CACHE_DIR/HF_HOME there"
  } else { Set-SttEnvironment }

  $uv = Join-Path $Stt "bin\uv-$UvVersion\uv.exe"
  Install-Uv $uv
  $venv = Join-Path $Stt 'venv'
  $py = Join-Path $venv 'Scripts\python.exe'
  if ($DryRun) {
    Write-Log "DRY RUN: would run uv python install $PythonVersion; uv venv $venv; uv pip install -r $requirements"
    foreach ($m in $Model) { Write-Log "DRY RUN: would download faster-whisper model '$m' -> $Stt\models\$m$(if (Test-Path (Join-Path $Stt "models\$m\model.bin")) { ' (already present)' })" }
    return
  }
  if ((Invoke-Native $uv @('python', 'install', $PythonVersion, '--no-bin', '--no-registry')) -ne 0) { throw 'uv python install failed' }
  if (-not (Test-Path -LiteralPath $py)) {
    if ((Invoke-Native $uv @('venv', '--python', $PythonVersion, $venv)) -ne 0) { throw 'uv venv failed' }
  }
  if ((Invoke-Native $uv @('pip', 'install', '--python', $py, '-r', $requirements)) -ne 0) { throw 'uv pip install failed' }

  foreach ($m in $Model) {
    $dir = Join-Path $Stt "models\$m"
    if (Test-Path -LiteralPath (Join-Path $dir 'model.bin')) { Write-Log "model present: $dir"; continue }
    $code = "from faster_whisper.utils import download_model; print(download_model('$m', output_dir=r'$dir'))"
    if ((Invoke-Native $py @('-I', '-c', $code)) -ne 0) { throw "model download failed: $m" }
  }
  if ((Invoke-Native $py @('-I', $server, '--check')) -ne 0) { throw 'server.py --check failed (CUDA not usable from the venv)' }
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
