<#
.SYNOPSIS
  Install the LLM fine-tune stack (Unsloth QLoRA, native Windows, CUDA 12.6) into C:\local-llm\train\unsloth.

.DESCRIPTION
  Runs ON the box, from any directory. Uses the box uv (C:\local-llm\bin\uv\uv.exe) to install a
  managed CPython 3.12 into train\python (--no-registry) and a venv into train\unsloth\venv, installs
  scripts\train\requirements-unsloth.txt with --torch-backend cu126 (driver 560.94 = CUDA 12.6), then
  downloads the smoke-test base model into train\hf. Every cache (UV_CACHE_DIR, HF_HOME, TEMP/TMP,
  XDG, TRITON_CACHE_DIR, pip) is pointed inside train\ first. Finishes with an import + CUDA check.
  With -Smoke it also runs smoke_llm.py (a 1-step QLoRA); the GPU needs ~5 GB free for it, which on
  this box means local-llm-llm must be stopped first (this script never stops services).
  Ends with OK / FAILED and exit code (0 ok, 1 prerequisite missing, 2 failed).

.PARAMETER Model
  Hugging Face repo of the smoke-test base model (pre-quantized 4-bit Qwen3).
.PARAMETER Smoke
  Run the 1-step QLoRA smoke after installing (adapter -> train\runs\smoke-llm).
.PARAMETER DryRun
  Install nothing; report what is present or would be done.
#>
[CmdletBinding()]
param(
  [string]$Model = 'unsloth/Qwen3-1.7B-unsloth-bnb-4bit',
  [switch]$Smoke,
  [switch]$DryRun,
  [string]$Root = 'C:\local-llm'
)
Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
$ScriptName = 'install-unsloth'
$PythonVersion = '3.12'
$TorchBackend = 'cu126'
$Train = Join-Path $Root 'train'

function Set-TrainEnvironment {
  foreach ($d in 'python', 'cache\uv', 'cache\pip', 'cache\xdg', 'cache\triton', 'hf', 'tmp', 'logs', 'runs') { New-Item -ItemType Directory -Force -Path (Join-Path $Train $d) | Out-Null }
  $env:TEMP = Join-Path $Train 'tmp'; $env:TMP = $env:TEMP
  $env:UV_CACHE_DIR = Join-Path $Train 'cache\uv'
  $env:UV_PYTHON_INSTALL_DIR = Join-Path $Train 'python'
  $env:UV_PYTHON_BIN_DIR = Join-Path $Train 'python\bin'
  $env:UV_PYTHON_PREFERENCE = 'only-managed'
  $env:UV_NO_CONFIG = '1'
  $env:UV_LINK_MODE = 'copy'
  $env:XDG_CACHE_HOME = Join-Path $Train 'cache\xdg'; $env:XDG_DATA_HOME = $env:XDG_CACHE_HOME; $env:XDG_CONFIG_HOME = $env:XDG_CACHE_HOME
  $env:HF_HOME = Join-Path $Train 'hf'; $env:HF_HUB_DISABLE_TELEMETRY = '1'
  $env:PIP_CACHE_DIR = Join-Path $Train 'cache\pip'
  $env:PYTHONUNBUFFERED = '1'
  $env:TRITON_CACHE_DIR = Join-Path $Train 'cache\triton'
  $env:TORCHINDUCTOR_CACHE_DIR = Join-Path $Train 'cache\inductor'
  $env:UNSLOTH_DISABLE_STATISTICS = '1'
  Set-Location -LiteralPath $Train
  [Environment]::CurrentDirectory = $Train
}

function Invoke-Main {
  Write-Log "Install Unsloth (Python $PythonVersion, torch backend $TorchBackend, model $Model) into $Train ($(if ($DryRun) { 'dry run' } else { 'execute' }))"
  if (-not (Test-Path -LiteralPath $Root)) { Complete-Run 1 "$Root missing (run scripts\host\prepare.ps1 first)" }
  $uv = Join-Path $Root 'bin\uv\uv.exe'
  if (-not (Test-Path -LiteralPath $uv)) { Complete-Run 1 "uv missing: $uv" }
  $requirements = Join-Path $PSScriptRoot 'requirements-unsloth.txt'
  $smokePy = Join-Path $PSScriptRoot 'smoke_llm.py'
  foreach ($f in $requirements, $smokePy) { if (-not (Test-Path -LiteralPath $f)) { Complete-Run 1 "missing $f (copy the whole scripts\train folder)" } }
  Write-Log ('disk C: free {0:N1} GB' -f ((Get-PSDrive C).Free / 1GB))
  $venv = Join-Path $Train 'unsloth\venv'
  $py = Join-Path $venv 'Scripts\python.exe'
  if ($DryRun) {
    Write-Log "DRY RUN: would point TEMP/UV_CACHE_DIR/HF_HOME/TRITON_CACHE_DIR into $Train"
    Write-Log "DRY RUN: would run uv python install $PythonVersion --no-registry; uv venv $venv$(if (Test-Path $py) { ' (present)' }); uv pip install --torch-backend $TorchBackend -r $requirements"
    Write-Log "DRY RUN: would download $Model into $Train\hf$(if ($Smoke) { "; then run smoke_llm.py -> $Train\runs\smoke-llm" })"
    return
  }
  Set-TrainEnvironment
  if ((Invoke-Native $uv @('python', 'install', $PythonVersion, '--no-bin', '--no-registry')) -ne 0) { throw 'uv python install failed' }
  if (-not (Test-Path -LiteralPath $py)) {
    if ((Invoke-Native $uv @('venv', '--python', $PythonVersion, $venv)) -ne 0) { throw 'uv venv failed' }
  }
  if ((Invoke-Native $uv @('pip', 'install', '--python', $py, '--torch-backend', $TorchBackend, '-r', $requirements)) -ne 0) { throw 'uv pip install failed' }
  $code = "from huggingface_hub import snapshot_download; print(snapshot_download('$Model'))"
  if ((Invoke-Native $py @('-I', '-c', $code)) -ne 0) { throw "model download failed: $Model" }
  if ((Invoke-Native $py @('-I', $smokePy, '--check')) -ne 0) { throw 'import/CUDA check failed' }
  if ($Smoke) {
    $out = Join-Path $Train 'runs\smoke-llm'
    if ((Invoke-Native $py @('-I', $smokePy, '--model', $Model, '--out', $out)) -ne 0) { throw 'QLoRA smoke failed' }
  }
}

# ---- run block (inline by design: every scripts/<area>/<verb>.ps1 carries the same ~20 lines) ----
function Write-Log([string]$Message) {
  $line = '{0} {1}' -f (Get-Date -Format 'HH:mm:ss'), $Message
  Write-Host $line
  if ($script:LogFile) { Add-Content -LiteralPath $script:LogFile -Value $line -Encoding UTF8 }
}
function Start-LogFile {
  $dir = Join-Path $Root 'train\logs'
  if (-not $DryRun -and (Test-Path -LiteralPath $Root)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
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
