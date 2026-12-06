<#
.SYNOPSIS
  Select voice reference files for the skippy voice.
.DESCRIPTION
  Converts the mp3 to 24 kHz / 16 kHz mono WAV, finds speech chunks with ffmpeg silencedetect (in a
  venv under .tmp), picks ~20 s / ~10 s / ~6 s reference clips plus a ~5 min fine-tune set, and transcribes only the picks via the box STT service.
  Output (gitignored, never commit audio): <repo>\.tmp\voices\{wav,clips,manifest.json}.
  The source mp3 is only read. -DryRun prints the plan and changes nothing.
#>
[CmdletBinding()]
param(
    [string]$Source = 'reference.mp3',
    [string]$OutDir,
    [string]$SttUrl = 'http://192.0.2.10:8081',
    [switch]$DryRun
)
$ErrorActionPreference = 'Stop'
try {
    if (-not $OutDir) {
        $common = (& git -C $PSScriptRoot rev-parse --path-format=absolute --git-common-dir).Trim()
        $OutDir = Join-Path (Split-Path $common -Parent) '.tmp\voices'
    }
    $py = Join-Path $OutDir 'venv\Scripts\python.exe'
    $wav = Join-Path $OutDir 'wav'
    $steps = @(
        "check source exists: $Source",
        "ffmpeg -> $wav\skippy_24k.wav, skippy_16k.wav (mono)",
        "uv venv + pip numpy soundfile -> $OutDir\venv",
        "select_clips.py -> $OutDir\clips, transcript.json, manifest.json"
    )
    if ($DryRun) { $steps | ForEach-Object { "DRYRUN: $_" }; 'OK (dry run)'; return }

    if (-not (Test-Path $Source)) { throw "source not found: $Source" }
    if (-not (Get-Command ffmpeg -ErrorAction SilentlyContinue)) { throw 'ffmpeg missing: winget install Gyan.FFmpeg' }
    New-Item -ItemType Directory -Force $wav | Out-Null
    foreach ($r in 24000, 16000) {
        $o = Join-Path $wav "skippy_$($r / 1000)k.wav"
        if (-not (Test-Path $o)) { & ffmpeg -hide_banner -loglevel error -y -i $Source -ac 1 -ar $r -c:a pcm_s16le $o; if ($LASTEXITCODE) { throw 'ffmpeg failed' } }
    }
    if (-not (Test-Path $py)) {
        & uv venv (Join-Path $OutDir 'venv') --python 3.12; if ($LASTEXITCODE) { throw 'uv venv failed' }
        & uv pip install --python $py numpy soundfile; if ($LASTEXITCODE) { throw 'pip install failed' }
    }
    & $py -I (Join-Path $PSScriptRoot 'select_clips.py') (Join-Path $wav 'skippy_16k.wav') (Join-Path $wav 'skippy_24k.wav') $OutDir $SttUrl
    if ($LASTEXITCODE) { throw 'select_clips.py failed' }
    "manifest: $OutDir\manifest.json"
    'OK'
} catch { "FAILED: $_"; exit 1 }
