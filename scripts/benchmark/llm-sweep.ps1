<#
.SYNOPSIS
  LLM tuning sweep ON the box: start llama-server per setting on a spare loopback port, measure VRAM
  and coding speed, stop it. Run from any directory.

.DESCRIPTION
  The local-llm-llm service holds the GPU share this sweep needs, so with -StopService it is stopped
  first and ALWAYS started again at the end (times logged). Without -StopService the script refuses
  while the service runs. Per setting ("N/ctx/moeCacheMiB/slots", e.g. "30/16384/0/1"):
    1. scripts\serving\start.ps1 -Background on 127.0.0.1:<Port> with those flags;
    2. after one warm request: llama-server dedicated VRAM (Windows GPU counter) and card total (nvidia-smi);
    3. -Runs coding requests: the -CodeFile files (real repo scripts) + an edit request, max_tokens
       -MaxTokens, cache_prompt off so every run re-processes the whole prompt (prompt tok/s is real);
    4. stops that llama-server.
  Results: logs\benchmark\sweep-<stamp>\{results.jsonl,summary.md} under -Root.
  Exit codes: 0 ok, 1 prerequisite missing, 2 failed.

.PARAMETER Settings
  One or more "N/ctx/moeCacheMiB/slots" strings.
.PARAMETER DryRun
  Print the settings and files; start and stop nothing.
#>
[CmdletBinding()]
param(
  [Parameter(Mandatory)][string[]]$Settings,
  [string[]]$CodeFile = @('C:\local-llm\scripts\service\install.ps1', 'C:\local-llm\scripts\voice\livekit\install.ps1'),
  [int]$Runs = 3,
  [int]$MaxTokens = 600,
  [int]$Port = 8090,
  [switch]$StopService,
  [switch]$DryRun,
  [string]$Root = 'C:\local-llm'
)
Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
$ScriptName = 'llm-sweep'
$Service = 'local-llm-llm'

function Get-Prompt {
  $parts = foreach ($f in $CodeFile) { "File $(($f -split '\\')[-2..-1] -join '/'):`n`n``````powershell`n$(Get-Content -Raw -LiteralPath $f)`n```````n" }
  ($parts -join "`n") + "`nEdit request: in service/install.ps1, make Wait-AllHealthy report which service failed and how " +
    'long it waited; in livekit/install.ps1, make Install-Binary retry the download once before failing. ' +
    'Show the changed functions in full, then a short explanation.'
}

function Get-LlamaVramMiB([int]$ProcessId) {
  $s = (Get-Counter '\GPU Process Memory(*)\Dedicated Usage' -ErrorAction SilentlyContinue).CounterSamples |
    Where-Object { $_.InstanceName -like "pid_$($ProcessId)_*" } | Measure-Object CookedValue -Sum
  [int]($s.Sum / 1MB)
}
function Get-CardMiB { [int]((& nvidia-smi --query-gpu=memory.used --format=csv,noheader,nounits) | Select-Object -First 1) }

function Invoke-Chat([string]$Content, [int]$Max) {
  $body = @{ model = 'qwen4-35b-a3b'; max_tokens = $Max; cache_prompt = $false; messages = @(@{ role = 'user'; content = $Content }) } | ConvertTo-Json -Depth 5
  try { Invoke-RestMethod -Method Post -ContentType 'application/json; charset=utf-8' -TimeoutSec 600 "http://127.0.0.1:$Port/v1/chat/completions" -Body ([Text.Encoding]::UTF8.GetBytes($body)) }
  catch { throw "chat failed: $($_.Exception.Message) $($_.ErrorDetails.Message)" }
}

function Measure-Setting([string]$Setting, [string]$Prompt, [string]$Jsonl) {
  $n, $ctx, $cache, $slots = $Setting -split '/' | ForEach-Object { [int]$_ }
  $start = Join-Path $Root 'scripts\serving\start.ps1'
  Write-Log "setting $Setting (n-cpu-moe $n, ctx $ctx, moe-cache $cache MiB, slots $slots)"
  $null = & powershell -NoProfile -ExecutionPolicy Bypass -File $start -Background -Port $Port -ListenAddress 127.0.0.1 `
    -NCpuMoe $n -Context $ctx -MoeCacheMib $cache -Parallel $slots -Root $Root
  $p = Get-Process llama-server -ErrorAction SilentlyContinue | Where-Object { $_.Path -like "$Root\bin\*" } | Select-Object -First 1
  if ($LASTEXITCODE -ne 0 -or -not $p) { Write-Log "  did not start (exit $LASTEXITCODE; likely out of VRAM, see newest logs\llama-server-*.log)"; return }
  try {
    $null = Invoke-Chat 'Say OK.' 5
    $row = [ordered]@{ setting = $Setting; n_cpu_moe = $n; ctx = $ctx; moe_cache_mib = $cache; slots = $slots
      llm_vram_mib = (Get-LlamaVramMiB $p.Id); card_mib = (Get-CardMiB); runs = @() }
    for ($i = 1; $i -le $Runs; $i++) {
      $t = (Invoke-Chat $Prompt $MaxTokens).timings
      $row.runs += [ordered]@{ prompt_n = $t.prompt_n; prompt_tps = [Math]::Round($t.prompt_per_second, 1)
        predicted_n = $t.predicted_n; gen_tps = [Math]::Round($t.predicted_per_second, 1) }
    }
    $row.card_mib_after = Get-CardMiB
    $line = $row | ConvertTo-Json -Compress -Depth 4
    Add-Content -LiteralPath $Jsonl -Value $line -Encoding UTF8
    Write-Log "  $line"
  } catch { Write-Log "  setting $Setting failed: $($_.Exception.Message)" } finally {
    Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue
    Start-Sleep -Seconds 3
  }
}

function Write-Summary([string]$Jsonl, [string]$Md) {
  $med = { param($v) $s = @($v | Sort-Object); $s[[int][Math]::Floor($s.Count / 2)] }
  $lines = @('| N cpu-moe | ctx | moe-cache MiB | slots | LLM VRAM MiB | card MiB (all services) | prompt tok/s (median) | gen tok/s runs | gen tok/s median |', '|---|---|---|---|---|---|---|---|---|')
  foreach ($r in @(Get-Content -LiteralPath $Jsonl | ForEach-Object { $_ | ConvertFrom-Json })) {
    $g = @($r.runs | ForEach-Object { $_.gen_tps }); $pp = @($r.runs | ForEach-Object { $_.prompt_tps })
    $lines += "| $($r.n_cpu_moe) | $($r.ctx) | $($r.moe_cache_mib) | $($r.slots) | $($r.llm_vram_mib) | $($r.card_mib_after) | $(& $med $pp) ($($r.runs[0].prompt_n) tok) | $($g -join ', ') | $(& $med $g) |"
  }
  $lines | Set-Content -LiteralPath $Md -Encoding UTF8
  $lines | ForEach-Object { Write-Log $_ }
}

function Invoke-Main {
  # powershell -File passes "a,b" as one string, so split here too.
  $script:Settings = @($Settings | ForEach-Object { $_ -split ',' } | Where-Object { $_ })
  foreach ($s in $Settings) { if ($s -notmatch '^\d+/\d+/\d+/\d+$') { Complete-Run 1 "bad setting '$s' (want N/ctx/moeCacheMiB/slots)" } }
  $script:CodeFile = @($CodeFile | ForEach-Object { $_ -split ',' } | Where-Object { $_ })
  foreach ($f in $CodeFile + (Join-Path $Root 'scripts\serving\start.ps1')) { if (-not (Test-Path -LiteralPath $f)) { Complete-Run 1 "missing $f" } }
  $running = (Get-Service $Service -ErrorAction SilentlyContinue).Status -eq 'Running'
  if ($DryRun) { Write-Log "DRY RUN: settings $($Settings -join ' '); files $($CodeFile -join ', '); runs $Runs; port $Port; service running: $running"; return }
  if ($running -and -not $StopService) { Complete-Run 1 "$Service is running and holds the GPU share; rerun with -StopService (it is started again at the end)" }
  $out = Join-Path $Root "logs\benchmark\sweep-$(Get-Date -Format yyyyMMdd-HHmmss)"
  New-Item -ItemType Directory -Force -Path $out | Out-Null
  $jsonl = Join-Path $out 'results.jsonl'
  $prompt = Get-Prompt
  try {
    if ($running) { Stop-Service $Service; Write-Log "service $Service stopped at $(Get-Date -Format HH:mm:ss)" }
    foreach ($s in $Settings) { Measure-Setting $s $prompt $jsonl }
  } finally {
    if ($running) {
      Start-Service $Service
      $deadline = (Get-Date).AddSeconds(300)
      while ((Get-Date) -lt $deadline) {
        try { if ((Invoke-WebRequest -UseBasicParsing -TimeoutSec 5 'http://127.0.0.1:8080/health').StatusCode -eq 200) { break } } catch { }
        Start-Sleep -Seconds 3
      }
      Write-Log "service $Service started again; healthy at $(Get-Date -Format HH:mm:ss)"
    }
  }
  if (Test-Path -LiteralPath $jsonl) { Write-Summary $jsonl (Join-Path $out 'summary.md') }
  Write-Log "results: $out"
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
$script:LogFile = $null
Start-LogFile
try { Invoke-Main } catch { Complete-Run 2 $_.Exception.Message }
Complete-Run 0
