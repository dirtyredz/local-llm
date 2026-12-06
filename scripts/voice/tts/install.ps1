<#
.SYNOPSIS
  Install a text-to-speech engine (XTTS-v2 or F5-TTS, CUDA) into C:\local-llm\tts.

.DESCRIPTION
  Runs ON the box, from any directory. Fetches a pinned uv (SHA-256 checked) into tts\bin, lets it
  install a managed CPython 3.12 into tts\python and one venv per engine (tts\venv-<engine>, so the
  engines' torch/transformers pins never collide), installs scripts\voice\tts\requirements-<engine>.txt
  with CUDA 12.6 torch wheels, then downloads the engine's model files from Hugging Face into
  tts\models\<repo-name>. Every cache uv, pip, Hugging Face, torch or Python could use (UV_CACHE_DIR,
  HF_HOME, TORCH_HOME, TEMP/TMP, XDG dirs) is pointed inside tts\ first. Finishes with
  server.py --check (CUDA visible from the venv).
  Ends with OK / FAILED and exit code (0 ok, 1 prerequisite missing, 2 failed).

.PARAMETER Engine
  Engines to install: xtts, f5.
.PARAMETER DryRun
  Download and install nothing; report what is present or would be fetched.
#>
[CmdletBinding()]
param(
  [ValidateSet('xtts', 'f5')][string[]]$Engine = @('xtts'),
  [switch]$DryRun,
  [string]$Root = 'C:\local-llm'
)
Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
$ScriptName = 'tts-install'
$UvVersion = '0.13.13'
$UvZip = @{ Url = "https://github.com/astral-sh/uv/releases/download/$UvVersion/uv-x86_64-pc-windows-msvc.zip"; Sha = 'b656d0fee47bfac6d2656743c74131b248aaadcfa7359fa0b0c05b07d8ed576a' }
$PythonVersion = '3.12'
$TorchBackend = 'cu126'   # driver 560.94 = CUDA 12.6
$Tts = Join-Path $Root 'tts'
# Hugging Face repos per engine: repo id + the files the engine needs (license file included).
$Models = @{
  xtts = @(@{ Repo = 'coqui/XTTS-v2'; Files = @('config.json', 'model.pth', 'vocab.json', 'speakers_xtts.pth', 'dvae.pth', 'mel_stats.pth', 'LICENSE.txt') })
  f5   = @(@{ Repo = 'SWivid/F5-TTS'; Files = @('F5TTS_v1_Base/model_1250000.safetensors', 'F5TTS_v1_Base/vocab.txt', 'README.md') },
           @{ Repo = 'charactr/vocos-mel-24khz'; Files = @('config.yaml', 'pytorch_model.bin', 'README.md') })
}

function Set-TtsEnvironment {
  foreach ($d in 'bin', 'downloads', 'python', 'cache\uv', 'cache\xdg', 'cache\torch', 'hf', 'models', 'tmp', 'logs', 'samples') { New-Item -ItemType Directory -Force -Path (Join-Path $Tts $d) | Out-Null }
  $env:TEMP = Join-Path $Tts 'tmp'; $env:TMP = $env:TEMP
  $env:UV_CACHE_DIR = Join-Path $Tts 'cache\uv'
  $env:UV_PYTHON_INSTALL_DIR = Join-Path $Tts 'python'
  $env:UV_PYTHON_BIN_DIR = Join-Path $Tts 'python\bin'
  $env:UV_PYTHON_PREFERENCE = 'only-managed'
  $env:UV_NO_CONFIG = '1'
  $env:UV_HTTP_TIMEOUT = '300'
  $env:XDG_CACHE_HOME = Join-Path $Tts 'cache\xdg'; $env:XDG_DATA_HOME = $env:XDG_CACHE_HOME; $env:XDG_CONFIG_HOME = $env:XDG_CACHE_HOME
  $env:HF_HOME = Join-Path $Tts 'hf'; $env:HF_HUB_DISABLE_TELEMETRY = '1'
  $env:TORCH_HOME = Join-Path $Tts 'cache\torch'
  $env:PIP_CACHE_DIR = Join-Path $Tts 'cache\pip'
  Set-Location -LiteralPath $Tts
  [Environment]::CurrentDirectory = $Tts
}

function Install-Uv([string]$UvExe) {
  if (Test-Path -LiteralPath $UvExe) { Write-Log "uv present: $UvExe"; return }
  $zip = Join-Path $Tts "downloads\uv-$UvVersion.zip"
  if ($DryRun) { Write-Log "DRY RUN: would download $($UvZip.Url) -> $zip and extract to $(Split-Path -Parent $UvExe)"; return }
  if ((Invoke-Native 'curl.exe' @('-L', '-sS', '--fail', '--retry', '5', '-o', $zip, $UvZip.Url)) -ne 0) { throw "uv download failed" }
  if ((Get-FileHash -LiteralPath $zip -Algorithm SHA256).Hash.ToLower() -ne $UvZip.Sha) { throw "SHA-256 mismatch: $zip" }
  New-Item -ItemType Directory -Force -Path (Split-Path -Parent $UvExe) | Out-Null
  if ((Invoke-Native 'tar.exe' @('-xf', $zip, '-C', (Split-Path -Parent $UvExe))) -ne 0) { throw "extract failed: $zip" }
  if (-not (Test-Path -LiteralPath $UvExe)) { throw "uv.exe missing after extract: $UvExe" }
}

function Install-Engine([string]$Uv, [string]$Name) {
  $requirements = Join-Path $PSScriptRoot "requirements-$Name.txt"
  $venv = Join-Path $Tts "venv-$Name"
  $py = Join-Path $venv 'Scripts\python.exe'
  if ($DryRun) {
    Write-Log "DRY RUN: would run uv venv $venv; uv pip install --torch-backend $TorchBackend -r $requirements"
    foreach ($m in $Models[$Name]) { Write-Log "DRY RUN: would download $($m.Repo) [$($m.Files -join ', ')] -> $Tts\models\$(Split-Path -Leaf $m.Repo)" }
    return
  }
  if (-not (Test-Path -LiteralPath $py)) {
    if ((Invoke-Native $Uv @('venv', '--python', $PythonVersion, $venv)) -ne 0) { throw "uv venv failed: $venv" }
  }
  if ((Invoke-Native $Uv @('pip', 'install', '--python', $py, '--torch-backend', $TorchBackend, '-r', $requirements)) -ne 0) { throw "uv pip install failed: $Name" }
  foreach ($m in $Models[$Name]) {
    $dir = Join-Path $Tts "models\$(Split-Path -Leaf $m.Repo)"
    $files = ($m.Files | ForEach-Object { "'$_'" }) -join ','
    $code = "from huggingface_hub import hf_hub_download as d; [print(d('$($m.Repo)', f, local_dir=r'$dir')) for f in [$files]]"
    if ((Invoke-Native $py @('-I', '-c', $code)) -ne 0) { throw "model download failed: $($m.Repo)" }
  }
  if ((Invoke-Native $py @('-I', (Join-Path $PSScriptRoot 'server.py'), '--check')) -ne 0) { throw "server.py --check failed for $Name (CUDA not usable from the venv)" }
}

function Invoke-Main {
  Write-Log "Install TTS (uv $UvVersion, Python $PythonVersion, torch $TorchBackend, engines $($Engine -join ',')) into $Tts ($(if ($DryRun) { 'dry run' } else { 'execute' }))"
  if (-not (Test-Path -LiteralPath $Root)) { Complete-Run 1 "$Root missing (run scripts\host\prepare.ps1 first)" }
  foreach ($t in 'curl.exe', 'tar.exe') { if (-not (Get-Command $t -ErrorAction SilentlyContinue)) { Complete-Run 1 "$t not found" } }
  $need = @((Join-Path $PSScriptRoot 'server.py')) + @($Engine | ForEach-Object { Join-Path $PSScriptRoot "requirements-$_.txt"; Join-Path $PSScriptRoot "engines\$_.py" })
  foreach ($f in $need) { if (-not (Test-Path -LiteralPath $f)) { Complete-Run 1 "missing $f (copy the whole scripts\voice\tts folder)" } }
  Write-Log ('disk C: free {0:N1} GB' -f ((Get-PSDrive C).Free / 1GB))
  if ($DryRun) {
    Write-Log "DRY RUN: would create $Tts\{bin,downloads,python,cache,hf,models,tmp,logs,samples} and point TEMP/UV_CACHE_DIR/HF_HOME/TORCH_HOME there"
  } else { Set-TtsEnvironment }

  $uv = Join-Path $Tts "bin\uv-$UvVersion\uv.exe"
  Install-Uv $uv
  if ($DryRun) { Write-Log "DRY RUN: would run uv python install $PythonVersion --no-bin --no-registry" }
  elseif ((Invoke-Native $uv @('python', 'install', $PythonVersion, '--no-bin', '--no-registry')) -ne 0) { throw 'uv python install failed' }
  foreach ($e in $Engine) { Install-Engine $uv $e }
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
