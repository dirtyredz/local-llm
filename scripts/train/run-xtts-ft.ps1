<#
.SYNOPSIS
  Bounded XTTS-v2 fine-tune on the skippy dataset: frees the GPU, trains, ALWAYS brings the services back.

.DESCRIPTION
  Runs ON the box (admin), from any directory; safe to launch detached over ssh (everything goes to
  train\logs\run-xtts-ft-<stamp>.log, and the final line is OK / FAILED).
    1. If train\data\skippy\heldout.txt is absent, scripts\train\split-heldout.py moves 8 clips out of
       metadata_train.csv (they are never trained on).
    2. Stops local-llm-voice (if running), local-llm-llm, local-llm-tts (STT stays) and waits until the GPU
       has been freed (used VRAM under -FreeBelowMiB).
    3. Runs scripts\train\xtts_ft.py with train\xtts-ft\venv on train\data\skippy -> train\runs\xtts-skippy-<stamp>\
       (a checkpoint every epoch; wall time per epoch and peak VRAM from nvidia-smi sampling every 5 s are logged).
       The trainer process TREE is killed (run reported FAILED, step 4 still happens) when: it runs longer than
       -TrainTimeoutMinutes (default 3 x (Epochs x 50 s + 60 s)), no new epoch line appears for -WatchdogMinutes
       (first epoch: +1 min for the model load), or the whole train window passes -MaxMinutes.
    4. In a finally block: starts local-llm-tts, then local-llm-llm (then local-llm-voice if it was running)
       and runs scripts\health\check.ps1 -Local. Prints the downtime seconds of each service.
  Pick the checkpoint afterwards: run folder = the path printed as "run folder"; point
  scripts\voice\tts\start.ps1 -Checkpoint <run folder> -Port 8083 at it.
  Exit codes: 0 ok, 1 prerequisite missing, 2 failed.

.PARAMETER Epochs
  6 for the real run; 2 for the timing run.
.PARAMETER GradAccum
  Gradient accumulation steps. The recipe default (126) gives < 1 optimizer step per epoch on a ~90 clip set
  (batch 2 x 126 = 252 clips per update), so the default here is 4 (effective batch 8). Override deliberately.
.PARAMETER TrainTimeoutMinutes
  Hard limit on the trainer; 0 = 3 x (Epochs x 50 s + 60 s load).
.PARAMETER WatchdogMinutes
  No new [epoch-done] within this long (first epoch: +1) kills the trainer tree.
.PARAMETER MaxMinutes
  Cap on the whole train window (services are restored afterwards regardless).
.PARAMETER DryRun
  Print the plan; stop, split or train nothing.
#>
[CmdletBinding()]
param(
  [int]$Epochs = 6,
  [int]$Batch = 2,
  [int]$GradAccum = 4,
  [double]$MaxMinutes = 30,
  [double]$TrainTimeoutMinutes = 0,
  [double]$WatchdogMinutes = 4,
  [int]$FreeBelowMiB = 4500,
  [int]$HeldOut = 8,
  [int]$KeepRuns = 2,
  [switch]$DryRun,
  [string]$Root = 'C:\local-llm'
)
Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
$ScriptName = 'run-xtts-ft'
$Train = Join-Path $Root 'train'
$Stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
$Data = Join-Path $Train 'data\skippy'
$RunDir = Join-Path $Train "runs\xtts-skippy-$Stamp"
$Py = Join-Path $Train 'xtts-ft\venv\Scripts\python.exe'
$Ft = Join-Path $PSScriptRoot 'xtts_ft.py'
$Split = Join-Path $PSScriptRoot 'split-heldout.py'
$Check = Join-Path $Root 'scripts\health\check.ps1'
$Base = Join-Path $Train 'models\XTTS-v2'

function Get-VramMiB {
  $o = & nvidia-smi --query-gpu=memory.used --format=csv,noheader,nounits 2>$null
  if ($LASTEXITCODE -ne 0 -or -not $o) { return -1 }
  return [int](@($o)[0]).Trim()
}

function Stop-GpuServices([string[]]$Names) {
  foreach ($n in $Names) {
    Write-Log "stop $n"
    $script:StopAt[$n] = Get-Date
    Stop-Service -Name $n -Force
  }
  $deadline = (Get-Date).AddSeconds(90)
  while ((Get-Date) -lt $deadline) {
    $used = Get-VramMiB
    if ($used -ge 0 -and $used -lt $FreeBelowMiB) { Write-Log "GPU freed: $used MiB in use"; return }
    Start-Sleep -Seconds 3
  }
  throw "GPU not freed within 90 s ($(Get-VramMiB) MiB in use, wanted < $FreeBelowMiB)"
}

function Stop-ProcessTree([int]$ProcessId) {
  & taskkill.exe /PID $ProcessId /T /F 2>&1 | Out-Null
  foreach ($p in @(Get-CimInstance Win32_Process -Filter "Name='python.exe'" | Where-Object { $_.ExecutablePath -like "$Train\*" })) {
    Write-Log "kill leftover trainer python pid $($p.ProcessId)"; Stop-Process -Id $p.ProcessId -Force -ErrorAction SilentlyContinue
  }
}

function Invoke-Trainer {
  $env:HF_HOME = Join-Path $Train 'hf'; $env:HF_HUB_DISABLE_TELEMETRY = '1'
  $env:TEMP = Join-Path $Train 'tmp'; $env:TMP = $env:TEMP
  $env:XDG_CACHE_HOME = Join-Path $Train 'cache\xdg'; $env:XDG_DATA_HOME = $env:XDG_CACHE_HOME; $env:XDG_CONFIG_HOME = $env:XDG_CACHE_HOME
  $env:MPLCONFIGDIR = Join-Path $Train 'cache\xdg\matplotlib'
  $env:PYTHONUNBUFFERED = '1'; $env:COQUI_TOS_AGREED = '1'; $env:WANDB_MODE = 'disabled'
  Set-Location -LiteralPath $Train
  [Environment]::CurrentDirectory = $Train
  $out = Join-Path $Train "logs\xtts-ft-$Stamp.out.log"; $err = Join-Path $Train "logs\xtts-ft-$Stamp.err.log"
  $trainArgs = @('-I', $Ft, '--data', $Data, '--base', $Base, '--out', $RunDir, '--epochs', $Epochs, '--batch', $Batch,
    '--grad-accum', $GradAccum, '--save-each-epoch')
  Write-Log "> $Py $($trainArgs -join ' ')"
  $t0 = Get-Date; $peak = 0; $seen = 0; $samples = 0
  $proc = Start-Process -FilePath $Py -ArgumentList $trainArgs -NoNewWindow -PassThru -RedirectStandardOutput $out -RedirectStandardError $err
  $null = $proc.Handle   # cache the handle, else ExitCode can read back empty
  $timedOut = $null
  $trainLimit = if ($TrainTimeoutMinutes -gt 0) { $TrainTimeoutMinutes } else { 3 * ($Epochs * 50 + 60) / 60 }
  $lastProgress = $t0
  while (-not $proc.HasExited) {
    Start-Sleep -Seconds 5
    $used = Get-VramMiB; if ($used -gt $peak) { $peak = $used }; $samples++
    foreach ($l in @(Get-Content -LiteralPath $out -ErrorAction SilentlyContinue | Select-String '^\[epoch-done\]' | Select-Object -Skip $seen)) { Write-Log $l.Line; $seen++; $lastProgress = Get-Date }
    $now = Get-Date
    $stallLimit = if ($seen -eq 0) { $WatchdogMinutes + 1 } else { $WatchdogMinutes }
    if (($now - $t0).TotalMinutes -ge $trainLimit) { $timedOut = "trainer exceeded the hard limit of {0:N1} min" -f $trainLimit }
    elseif (($now - $lastProgress).TotalMinutes -ge $stallLimit) { $timedOut = "no new epoch line for {0:N1} min (watchdog; $seen epoch(s) done)" -f $stallLimit }
    elseif ($now -ge $script:WindowEnd) { $timedOut = "window cap -MaxMinutes $MaxMinutes reached" }
    if ($timedOut) {
      Write-Log "KILL: $timedOut; killing trainer pid $($proc.Id) and its process tree"
      Stop-ProcessTree $proc.Id
      break
    }
  }
  foreach ($l in @(Get-Content -LiteralPath $out -ErrorAction SilentlyContinue | Select-String '^\[epoch-done\]' | Select-Object -Skip $seen)) { Write-Log $l.Line }
  $proc.WaitForExit()
  $secs = [int]((Get-Date) - $t0).TotalSeconds
  Write-Log "trainer finished: $secs s wall, peak VRAM (nvidia-smi, whole GPU incl. STT) $peak MiB over $samples samples; stdout $out, stderr $err"
  Get-Content -LiteralPath $out -Tail 3 -ErrorAction SilentlyContinue | ForEach-Object { Write-Log "  | $_" }
  if ($timedOut) { throw "trainer killed: $timedOut" }
  $resultPrinted = [bool](Select-String -LiteralPath $out -Pattern '"peak_vram_gib"' -Quiet -ErrorAction SilentlyContinue)
  $ckpt = @(Get-ChildItem -LiteralPath $RunDir -Recurse -Filter '*.pth' -ErrorAction SilentlyContinue).Count -gt 0
  if ($proc.ExitCode -ne 0 -and -not ($resultPrinted -and $ckpt)) { throw "trainer exited with '$($proc.ExitCode)' (result JSON printed: $resultPrinted, checkpoints: $ckpt); see $err" }
  Write-Log "run folder: $RunDir  (training output under run\training\GPT_XTTS_FT-*)"
}

function Wait-Ready([string[]]$Names) {
  $ports = @{ 'local-llm-tts' = 8082; 'local-llm-llm' = 8080; 'local-llm-voice' = 4390 }
  $allOk = $true
  foreach ($n in $Names) {
    $deadline = (Get-Date).AddSeconds(180); $ok = $false
    while (-not $ok -and (Get-Date) -lt $deadline) {
      try { $ok = (Invoke-WebRequest -UseBasicParsing -TimeoutSec 5 "http://127.0.0.1:$($ports[$n])/health").StatusCode -eq 200 } catch { }
      if (-not $ok) { Start-Sleep -Seconds 3 }
    }
    Write-Log "$n /health :$($ports[$n]) $(if ($ok) { 'ready' } else { 'NOT READY after 180 s' })"
    if (-not $ok) { $allOk = $false }
  }
  return $allOk
}

function Restore-Services([string[]]$Names) {
  foreach ($n in $Names) {
    if (-not (Get-Service -Name $n -ErrorAction SilentlyContinue)) { continue }
    if ((Get-Service -Name $n).Status -eq 'Running' -and -not $script:StopAt.ContainsKey($n)) { continue }
    try {
      Write-Log "start $n"
      Start-Service -Name $n
      if ($script:StopAt.ContainsKey($n)) { Write-Log ("downtime {0}: {1} s" -f $n, [int]((Get-Date) - $script:StopAt[$n]).TotalSeconds); $script:StopAt.Remove($n) }
    } catch { Write-Log "FAILED to start ${n}: $($_.Exception.Message)"; $script:RestoreFailed = $true }
  }
}

function Get-BestCheckpoint([string]$Dir = $RunDir) {
  $all = @(Get-ChildItem -LiteralPath $Dir -Recurse -File -Filter '*.pth' -ErrorAction SilentlyContinue | Where-Object { $_.Name -match '^(best_model|checkpoint_)' })
  $plain = @($all | Where-Object Name -eq 'best_model.pth')
  if ($plain) { return $plain[0] }
  $best = @($all | Where-Object Name -like 'best_model*' | Sort-Object LastWriteTime -Descending)
  if ($best) { return $best[0] }
  return @($all | Sort-Object LastWriteTime -Descending) | Select-Object -First 1
}

function Get-TreeBytes([string]$Path) {
  [long](@(Get-ChildItem -LiteralPath $Path -Recurse -File -ErrorAction SilentlyContinue) | Measure-Object Length -Sum).Sum
}

function Remove-Counted([string]$Path, [string]$What) {
  $b = Get-TreeBytes $Path
  Write-Log "delete $What $Path ($([int]($b / 1MB)) MiB)"
  Remove-Item -LiteralPath $Path -Recurse -Force
  return $b
}

# A run failed when it has no best_model*.pth and its trainer log never printed the result JSON.
function Test-FailedRun([System.IO.DirectoryInfo]$Dir) {
  $stamp = $Dir.Name -replace '^xtts-skippy-', ''
  $log = Join-Path $Train "logs\xtts-ft-$stamp.out.log"
  $hasBest = @(Get-ChildItem -LiteralPath $Dir.FullName -Recurse -File -Filter 'best_model*.pth' -ErrorAction SilentlyContinue).Count -gt 0
  $hasResult = (Test-Path -LiteralPath $log) -and (Select-String -LiteralPath $log -Pattern '"peak_vram_gib"' -Quiet)
  return (-not $hasBest -and -not $hasResult)
}

function Invoke-Retention {
  $freed = [long]0
  $runs = Join-Path $Train 'runs'
  $all = @(Get-ChildItem -LiteralPath $runs -Directory | Where-Object { $_.Name -match '^xtts-skippy-\d{8}-\d{6}$' -and $_.FullName -ne $RunDir })
  foreach ($d in @($all | Where-Object { Test-FailedRun $_ })) { $freed += Remove-Counted $d.FullName 'failed run' }
  $others = @(Get-ChildItem -LiteralPath $runs -Directory | Where-Object { $_.Name -match '^xtts-skippy-\d{8}-\d{6}$' -and $_.FullName -ne $RunDir } | Sort-Object Name -Descending)
  foreach ($d in @($others | Select-Object -Skip ([Math]::Max(0, $KeepRuns - 1)))) { $freed += Remove-Counted $d.FullName 'old run' }
  # every remaining run keeps only its best checkpoint (also repairs a run whose earlier retention was skipped)
  foreach ($d in @(@($RunDir) + @($others | Select-Object -First ([Math]::Max(0, $KeepRuns - 1)) | ForEach-Object FullName))) {
    $best = Get-BestCheckpoint $d
    if (-not $best) { continue }
    foreach ($f in @(Get-ChildItem -LiteralPath $d -Recurse -File -Filter '*.pth' | Where-Object { $_.Name -match '^(best_model|checkpoint_)' -and $_.FullName -ne $best.FullName })) {
      Write-Log "delete $($f.FullName) ($([int]($f.Length / 1MB)) MiB)"; $freed += $f.Length; Remove-Item -LiteralPath $f.FullName -Force
    }
    Write-Log "kept best checkpoint $($best.FullName)"
  }
  Write-Log "retention freed $([int]($freed / 1MB)) MiB"
}

function Invoke-Main {
  $plan = @("heldout split ($HeldOut clips) if $Data\heldout.txt is absent",
    'stop local-llm-voice (if running), local-llm-llm, local-llm-tts; wait for GPU free',
    "train $Epochs epochs, batch $Batch, grad-accum $GradAccum -> $RunDir (hard limit $(if ($TrainTimeoutMinutes -gt 0) { $TrainTimeoutMinutes } else { [Math]::Round(3 * ($Epochs * 50 + 60) / 60, 1) }) min, watchdog $WatchdogMinutes min, window cap $MaxMinutes min)",
    "on success: keep only the best checkpoint in the run, keep the newest $KeepRuns runs of xtts-skippy-*",
    'finally: start local-llm-tts, local-llm-llm (+ voice if it ran), wait for /health, health check -Local')
  $expectTrain = ($Epochs * 50 + 60) / 60.0
  $expectMin = [Math]::Ceiling(1 + $expectTrain + 3)
  $hardEnd = (Get-Date).AddMinutes($MaxMinutes + 1)
  Write-Log ("expected window ~{0} min, hard end {1:HH:mm} (trainer cut off then; services restore + readiness wait follow, up to ~9 min more)" -f $expectMin, $hardEnd)
  if ($DryRun) { $plan | ForEach-Object { Write-Log "DRY RUN: $_" }; return }
  $needed = @($Py, $Ft, $Split, $Check, (Join-Path $Data 'metadata_train.csv'), (Join-Path $Base 'model.pth'))
  foreach ($f in $needed) {
    if (-not (Test-Path -LiteralPath $f)) { Complete-Run 1 "missing $f" }
  }
  if ((Invoke-Native $Py @('-I', $Split, $Data, '--count', "$HeldOut")) -ne 0) { throw 'split-heldout.py failed' }
  $script:StopAt = @{}; $script:RestoreFailed = $false
  $candidates = @('local-llm-voice', 'local-llm-llm', 'local-llm-tts')
  $wasRunning = @($candidates | Where-Object { (Get-Service -Name $_ -ErrorAction SilentlyContinue).Status -eq 'Running' })
  $failure = $null; $t0 = Get-Date; $script:WindowEnd = $t0.AddMinutes($MaxMinutes)
  try {
    Stop-GpuServices $wasRunning; Invoke-Trainer
    Invoke-Retention
  } catch { $failure = $_.Exception.Message; Write-Log "ERROR: $failure" }
  finally {
    $restore = @('local-llm-tts', 'local-llm-llm', 'local-llm-voice' | Where-Object { $wasRunning -contains $_ })
    Restore-Services $restore
    $ready = Wait-Ready $restore
  }
  $health = Invoke-Native 'powershell.exe' @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $Check, '-Local', '-Root', $Root)
  Write-Log ("total downtime window: {0} s (stop of the first service to health check done)" -f [int]((Get-Date) - $t0).TotalSeconds)
  if ($failure) { Complete-Run 2 $failure }
  if ($script:RestoreFailed -or -not $ready -or $health -ne 0) { Complete-Run 2 "services not healthy after the run (ready $ready, health exit $health)" }
}

# ---- run block (inline by design: every scripts/<area>/<verb>.ps1 carries the same ~20 lines) ----
function Write-Log([string]$Message) {
  $line = '{0} {1}' -f (Get-Date -Format 'HH:mm:ss'), $Message
  Write-Host $line
  if ($script:LogFile) { Add-Content -LiteralPath $script:LogFile -Value $line -Encoding UTF8 }
}
function Start-LogFile {
  $dir = Join-Path $Root 'train\logs'
  if (Test-Path -LiteralPath $dir) { $script:LogFile = Join-Path $dir ('{0}-{1}.log' -f $ScriptName, $Stamp) }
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
