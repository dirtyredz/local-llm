<#
.SYNOPSIS
  Install the TTS voice fine-tune tooling (XTTS-v2 Coqui recipe, F5-TTS finetune_cli) under C:\local-llm\train.

.DESCRIPTION
  Runs ON the box, from any directory. With the box uv (C:\local-llm\bin\uv\uv.exe) and a managed
  CPython 3.12 in train\python (--no-registry):
    xtts: venv train\xtts-ft\venv <- requirements-xtts-ft.txt (coqui-tts 0.28.0 + its xtts_ft_demo
          recipe, driven by xtts_ft.py); base model files copied from tts\models\XTTS-v2 to
          train\models\XTTS-v2 (read only from the live service's folder).
    f5:   F5-TTS 1.2.0 release zip (SHA-256 pinned) -> train\src\F5-TTS-1.2.0, venv train\f5-ft\venv
          <- requirements-f5-ft.txt + editable install of that source; base checkpoint copied from
          tts\models\F5-TTS\F5TTS_v1_Base to train\models\F5TTS_v1_Base.
  All caches/TEMP/HF_HOME point inside train\. Finishes with import checks and each CLI's --help.
  -Smoke additionally trains each engine for a few steps on the first -SmokeClips clips of
  train\data\skippy (built by prepare-dataset.ps1); it needs several GB of free VRAM, so stop
  local-llm-llm first (this script never stops services). Outputs go to train\runs\smoke-<engine>.
  Ends with OK / FAILED and exit code (0 ok, 1 prerequisite missing, 2 failed).

.PARAMETER Engine
  xtts, f5, or both (comma-separated string accepted over SSH).
.PARAMETER DryRun
  Install nothing; report what is present or would be done.
#>
[CmdletBinding()]
param(
  [string[]]$Engine = @('xtts', 'f5'),
  [switch]$Smoke,
  [int]$SmokeClips = 4,
  [switch]$DryRun,
  [string]$Root = 'C:\local-llm'
)
Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
$ScriptName = 'install-tts-ft'
$PythonVersion = '3.12'
$TorchBackend = 'cu126'
$F5Version = '1.2.0'
$F5Zip = @{ Url = "https://github.com/SWivid/F5-TTS/archive/refs/tags/$F5Version.zip"; Sha = '45d4d35879f0b951f14a1e7252d538df316668c619f1e1ae308046cde13fa2b4' }
$Train = Join-Path $Root 'train'
$Engine = @($Engine | ForEach-Object { $_ -split ',' } | ForEach-Object { $_.Trim().ToLower() } | Where-Object { $_ })

function Set-TrainEnvironment {
  foreach ($d in 'python', 'cache\uv', 'cache\pip', 'cache\xdg', 'hf', 'tmp', 'logs', 'runs', 'src', 'models', 'downloads') { New-Item -ItemType Directory -Force -Path (Join-Path $Train $d) | Out-Null }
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
  $env:COQUI_TOS_AGREED = '1'
  $env:WANDB_MODE = 'disabled'
  $env:MPLCONFIGDIR = Join-Path $Train 'cache\xdg\matplotlib'
  Set-Location -LiteralPath $Train
  [Environment]::CurrentDirectory = $Train
}

function New-Venv([string]$Uv, [string]$Venv, [string[]]$InstallArgs) {
  $py = Join-Path $Venv 'Scripts\python.exe'
  if (-not (Test-Path -LiteralPath $py)) {
    if ((Invoke-Native $Uv @('venv', '--python', $PythonVersion, $Venv)) -ne 0) { throw "uv venv failed: $Venv" }
  }
  if ((Invoke-Native $Uv (@('pip', 'install', '--python', $py, '--torch-backend', $TorchBackend) + $InstallArgs)) -ne 0) { throw "uv pip install failed: $Venv" }
  return $py
}

function Copy-BaseModel([string]$From, [string]$To, [string[]]$Files) {
  New-Item -ItemType Directory -Force -Path $To | Out-Null
  foreach ($f in $Files) {
    if (Test-Path -LiteralPath (Join-Path $To $f)) { continue }
    $src = Join-Path $From $f
    if (-not (Test-Path -LiteralPath $src)) { throw "base model file missing: $src (run scripts\voice\tts\install.ps1 first)" }
    Copy-Item -LiteralPath $src -Destination $To
  }
  Write-Log "base model ready: $To"
}

# Windows PowerShell 5.1 `Set-Content -Encoding UTF8` writes a BOM, which breaks the Coqui CSV header check.
function Write-Utf8Lines([string]$Path, [string[]]$Lines) {
  [IO.File]::WriteAllLines($Path, $Lines, (New-Object Text.UTF8Encoding($false)))
}

function Get-SmokeRows([string]$Data) {
  $csv = Join-Path $Data 'metadata_train.csv'
  if (-not (Test-Path -LiteralPath $csv)) { throw "no dataset at $Data (run scripts\train\prepare-dataset.ps1 from devpc first)" }
  return @(Get-Content -LiteralPath $csv -Encoding UTF8 | Select-Object -Skip 1 -First $SmokeClips)
}

function Install-Xtts([string]$Uv) {
  $py = New-Venv $Uv (Join-Path $Train 'xtts-ft\venv') @('-r', (Join-Path $PSScriptRoot 'requirements-xtts-ft.txt'))
  $base = Join-Path $Train 'models\XTTS-v2'
  Copy-BaseModel (Join-Path $Root 'tts\models\XTTS-v2') $base @('config.json', 'dvae.pth', 'mel_stats.pth', 'model.pth', 'vocab.json')
  $ft = Join-Path $PSScriptRoot 'xtts_ft.py'
  if ((Invoke-Native $py @('-I', $ft, '--check')) -ne 0) { throw 'xtts_ft.py --check failed' }
  if ((Invoke-Native $py @('-I', $ft, '--help')) -ne 0) { throw 'xtts_ft.py --help failed' }
  if (-not $Smoke) { return }
  $data = Join-Path $Train 'data\skippy'
  $rows = Get-SmokeRows $data
  # The recipe requires the wavs under the CSV's folder, so the smoke CSVs sit beside the real ones.
  $header = 'audio_file|text|speaker_name'
  Write-Utf8Lines (Join-Path $data 'smoke_train.csv') (@($header) + $rows)
  Write-Utf8Lines (Join-Path $data 'smoke_eval.csv') @($header, $rows[0])
  $out = Join-Path $Train 'runs\smoke-xtts'
  if ((Invoke-Native $py @('-I', $ft, '--data', $data, '--train-csv', 'smoke_train.csv', '--eval-csv', 'smoke_eval.csv', '--base', $base, '--out', $out, '--epochs', '1', '--batch', '2', '--grad-accum', '1')) -ne 0) { throw 'XTTS smoke failed' }
}

function Install-F5([string]$Uv) {
  $src = Join-Path $Train "src\F5-TTS-$F5Version"
  if (-not (Test-Path -LiteralPath (Join-Path $src 'pyproject.toml'))) {
    $zip = Join-Path $Train "downloads\F5-TTS-$F5Version.zip"
    if ((Invoke-Native 'curl.exe' @('-L', '-sS', '--fail', '--retry', '5', '-o', $zip, $F5Zip.Url)) -ne 0) { throw 'F5-TTS download failed' }
    if ((Get-FileHash -LiteralPath $zip -Algorithm SHA256).Hash.ToLower() -ne $F5Zip.Sha) { throw "SHA-256 mismatch: $zip" }
    if ((Invoke-Native 'tar.exe' @('-xf', $zip, '-C', (Join-Path $Train 'src'))) -ne 0) { throw "extract failed: $zip" }
  }
  Write-Log "F5-TTS source: $src (zip SHA-256 $($F5Zip.Sha))"
  $py = New-Venv $Uv (Join-Path $Train 'f5-ft\venv') @('-r', (Join-Path $PSScriptRoot 'requirements-f5-ft.txt'), '-e', $src)
  $ckpt = Join-Path $Train 'models\F5TTS_v1_Base'
  Copy-BaseModel (Join-Path $Root 'tts\models\F5-TTS\F5TTS_v1_Base') $ckpt @('model_1250000.safetensors', 'vocab.txt')
  $cli = Join-Path $Train 'f5-ft\venv\Scripts\f5-tts_finetune-cli.exe'
  if ((Invoke-Native $cli @('--help')) -ne 0) { throw 'f5-tts_finetune-cli --help failed' }
  if ((Invoke-Native $py @('-m', 'f5_tts.train.datasets.prepare_csv_wavs', '--help')) -ne 0) { throw 'prepare_csv_wavs --help failed' }
  if (-not $Smoke) { return }
  $data = Join-Path $Train 'data\skippy'
  $rows = Get-SmokeRows $data
  $csv = Join-Path $Train 'data\skippy-smoke\metadata_f5.csv'
  New-Item -ItemType Directory -Force -Path (Split-Path -Parent $csv) | Out-Null
  $abs = $rows | ForEach-Object { $p = $_ -split '\|'; '{0}|{1}' -f (Join-Path $data $p[0]).Replace('\', '/'), $p[1] }
  Write-Utf8Lines $csv (@('audio_file|text') + $abs)
  $prepared = Join-Path $src 'data\skippy_smoke_pinyin'
  if ((Invoke-Native $py @('-m', 'f5_tts.train.datasets.prepare_csv_wavs', $csv, $prepared, '--workers', '1')) -ne 0) { throw 'F5 prepare_csv_wavs failed' }
  $ftArgs = @('--exp_name', 'F5TTS_v1_Base', '--dataset_name', 'skippy_smoke', '--finetune', '--pretrain', (Join-Path $ckpt 'model_1250000.safetensors'),
    '--tokenizer', 'pinyin', '--learning_rate', '1e-5', '--batch_size_per_gpu', '1600', '--batch_size_type', 'frame', '--max_samples', '4',
    '--epochs', '2', '--num_warmup_updates', '1', '--save_per_updates', '1000', '--last_per_updates', '1000', '--keep_last_n_checkpoints', '1')
  if ((Invoke-Native $cli $ftArgs) -ne 0) { throw 'F5 finetune smoke failed' }
}

function Invoke-Main {
  Write-Log "Install TTS fine-tune tooling ($($Engine -join ','); smoke $([bool]$Smoke)) into $Train ($(if ($DryRun) { 'dry run' } else { 'execute' }))"
  if (-not (Test-Path -LiteralPath $Root)) { Complete-Run 1 "$Root missing (run scripts\host\prepare.ps1 first)" }
  $uv = Join-Path $Root 'bin\uv\uv.exe'
  foreach ($f in $uv, (Join-Path $PSScriptRoot 'xtts_ft.py'), (Join-Path $PSScriptRoot 'requirements-xtts-ft.txt'), (Join-Path $PSScriptRoot 'requirements-f5-ft.txt')) {
    if (-not (Test-Path -LiteralPath $f)) { Complete-Run 1 "missing $f" }
  }
  foreach ($e in $Engine) { if ($e -notin 'xtts', 'f5') { Complete-Run 1 "unknown engine '$e' (xtts, f5)" } }
  Write-Log ('disk C: free {0:N1} GB' -f ((Get-PSDrive C).Free / 1GB))
  if ($DryRun) {
    if ('xtts' -in $Engine) { Write-Log "DRY RUN: xtts: venv $Train\xtts-ft\venv <- requirements-xtts-ft.txt; copy tts\models\XTTS-v2 -> $Train\models\XTTS-v2; xtts_ft.py --check$(if ($Smoke) { '; smoke -> runs\smoke-xtts' })" }
    if ('f5' -in $Engine) { Write-Log "DRY RUN: f5: $($F5Zip.Url) (SHA $($F5Zip.Sha)) -> $Train\src; venv $Train\f5-ft\venv <- requirements-f5-ft.txt + -e source; copy F5TTS_v1_Base -> $Train\models; finetune-cli --help$(if ($Smoke) { '; smoke -> src\F5-TTS-1.2.0\ckpts\skippy_smoke' })" }
    return
  }
  Set-TrainEnvironment
  if ((Invoke-Native $uv @('python', 'install', $PythonVersion, '--no-bin', '--no-registry')) -ne 0) { throw 'uv python install failed' }
  if ('xtts' -in $Engine) { Install-Xtts $uv }
  if ('f5' -in $Engine) { Install-F5 $uv }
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
