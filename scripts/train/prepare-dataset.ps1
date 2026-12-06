<#
.SYNOPSIS
  Build the Skippy voice fine-tune set on devpc and copy it to the box (C:\local-llm\train\data\skippy).

.DESCRIPTION
  Runs on devpc, from any directory. Reads scripts\voice\voices\prepare-clips.ps1's output in the main
  checkout's gitignored .tmp\voices (manifest.json, clips\ft_*, wav\skippy_{16,24}k.wav), then
  build_dataset.py (in that folder's venv: numpy + soundfile; needs ffmpeg) writes an LJSpeech-style
  set to .tmp\train-data\skippy: wavs\ (24 kHz mono), metadata.csv, metadata_train/eval.csv (Coqui
  XTTS recipe), metadata_f5.csv (F5-TTS prepare_csv_wavs input, box paths) and dataset.json. New
  segments are transcribed by the box STT (POST /v1/audio/transcriptions, 16 kHz mono WAV); the ft
  clips are re-transcribed for a STT-vs-manifest agreement check. The set then replaces
  C:\local-llm\train\data\skippy on the box (scp). Audio is never committed.
  -DryRun prints the plan and changes nothing. Ends with OK / FAILED.

.PARAMETER NoSegment
  Only the manifest's ft clips (~5 min); skip segmenting the rest of the input.
.PARAMETER NoCopy
  Build locally only; do not copy to the box.
#>
[CmdletBinding()]
param(
  [string]$VoicesDir,
  [string]$OutDir,
  [string]$SttUrl = 'http://192.0.2.10:8081',
  [string]$Box = 'user@192.0.2.10',
  [string]$SshKey = (Join-Path $HOME '.ssh\id_ed25519'),
  [string]$BoxData = 'C:\local-llm\train\data\skippy',
  [double]$MaxSeconds = 15,
  [switch]$NoSegment,
  [switch]$NoCopy,
  [switch]$DryRun
)
$ErrorActionPreference = 'Stop'
try {
  $common = (& git -C $PSScriptRoot rev-parse --path-format=absolute --git-common-dir).Trim()
  $repo = Split-Path $common -Parent
  if (-not $VoicesDir) { $VoicesDir = Join-Path $repo '.tmp\voices' }
  if (-not $OutDir) { $OutDir = Join-Path $repo '.tmp\train-data\skippy' }
  $py = Join-Path $VoicesDir 'venv\Scripts\python.exe'
  $builder = Join-Path $PSScriptRoot 'build_dataset.py'
  $steps = @(
    "inputs: $VoicesDir\{manifest.json,clips\ft_*_24k.wav,wav\skippy_16k.wav,wav\skippy_24k.wav}",
    "build_dataset.py -> $OutDir (wavs\, metadata*.csv, dataset.json); STT $SttUrl$(if ($NoSegment) { '; ft clips only' } else { "; + segments 2-$MaxSeconds s from the full input" })",
    $(if ($NoCopy) { 'no copy to the box' } else { "replace ${Box}:$BoxData with $OutDir (scp)" })
  )
  if ($DryRun) { $steps | ForEach-Object { "DRYRUN: $_" }; 'OK (dry run)'; return }

  foreach ($f in (Join-Path $VoicesDir 'manifest.json'), (Join-Path $VoicesDir 'wav\skippy_24k.wav'), $py) {
    if (-not (Test-Path $f)) { throw "missing $f (run scripts\voice\voices\prepare-clips.ps1 first)" }
  }
  if (-not (Get-Command ffmpeg -ErrorAction SilentlyContinue)) { throw 'ffmpeg missing: winget install Gyan.FFmpeg' }
  if (Test-Path $OutDir) { Remove-Item -Recurse -Force $OutDir }
  $buildArgs = @('-I', $builder, $VoicesDir, $OutDir, $SttUrl, $BoxData, '--max', "$MaxSeconds")
  if ($NoSegment) { $buildArgs += '--no-segment' }
  & $py @buildArgs
  if ($LASTEXITCODE) { throw 'build_dataset.py failed' }
  if (-not $NoCopy) {
    $ssh = @('-i', $SshKey, '-o', 'LogLevel=ERROR')
    & ssh @ssh $Box "if (Test-Path '$BoxData') { Remove-Item -Recurse -Force '$BoxData' }; New-Item -ItemType Directory -Force '$(Split-Path $BoxData -Parent)' | Out-Null"
    if ($LASTEXITCODE) { throw 'ssh prepare failed' }
    & scp @ssh -q -r $OutDir ("${Box}:" + $BoxData.Replace('\', '/'))
    if ($LASTEXITCODE) { throw 'scp failed' }
    $n = (& ssh @ssh $Box "(Get-ChildItem '$BoxData\wavs' -Filter *.wav).Count")
    "box: $BoxData ($n wavs)"
  }
  'OK'
} catch { "FAILED: $_"; exit 1 }
