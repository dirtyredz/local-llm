<#
.SYNOPSIS
  Combined voice + coding benchmark against the box (run on devpc, any directory; Node 22 + ffmpeg).
.DESCRIPTION
  All three services resident. Simple loop, -Runs each:
    1. warm all three, then total GPU memory (nvidia-smi over ssh);
    2. LLM alone: one coding request (a real repo file + review prompt, max_tokens -MaxTokens), tok/s;
    3. voice idle: TTS first audio (scripts\voice\tts\probe.mjs, one sentence) and STT final latency after
       END_OF_AUDIO over the websocket plus REST wall time (scripts\voice\stt\probe.mjs, one test WAV);
    4. voice under load: the same voice probes started once the LLM is generating, and that run's tok/s.
  Writes <repo>\.tmp\benchmark\<stamp>\{results.jsonl,summary.md}. Bars (plan Amendment 3): TTS first
  audio < ~500 ms, STT final after END_OF_AUDIO < ~0.5 s. -DryRun prints the plan only.
#>
[CmdletBinding()]
param(
  [int]$Runs = 3,
  [int]$MaxTokens = 600,
  [string]$HostName = '192.0.2.10',
  [string]$Clip,
  [string]$CodeFile,
  [string]$Text = 'Look, I already told you the reactor is fine, so stop poking at the controls.',
  [string]$Box = 'user@192.0.2.10',
  [string]$Key = "$HOME\.ssh\id_ed25519",
  [switch]$DryRun
)
$ErrorActionPreference = 'Stop'
$scripts = Split-Path $PSScriptRoot -Parent
$llm = "http://${HostName}:8080"; $stt = "http://${HostName}:8081"; $tts = "http://${HostName}:8082"

function Get-Median([double[]]$x) { $s = @($x | Where-Object { $_ -ne $null } | Sort-Object); if (-not $s) { return $null }; $s[[int][Math]::Floor($s.Count / 2)] }
function Invoke-Node([string[]]$ArgList) {
  $prev = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
  try { $o = & node @ArgList 2>&1; if ($LASTEXITCODE) { throw "node $($ArgList[0]) failed: $o" }; return $o } finally { $ErrorActionPreference = $prev }
}
function Get-Vram {
  $prev = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
  try { (& ssh -i $Key -o LogLevel=ERROR $Box 'nvidia-smi --query-gpu=memory.used,memory.total --format=csv,noheader,nounits' 2>&1 | Select-Object -Last 1) } finally { $ErrorActionPreference = $prev }
}
function Measure-Voice([string]$Out, [string]$Tag) {
  $t = Invoke-Node @((Join-Path $scripts 'voice\tts\probe.mjs'), '--url', $tts, '--runs', '1', '--text', $Text, '--out', $Out, '--tag', $Tag)
  $tr = $t | Where-Object { $_ -like '{"run"*' } | ConvertFrom-Json
  $s = Invoke-Node @((Join-Path $scripts 'voice\stt\probe.mjs'), '--url', $stt, '--audio', $Clip, '--start', '0', '--dur', "$script:ClipDur", '--no-ws', '--flush')
  $sr = (($s | Where-Object { $_ -like 'SUMMARY *' }) -replace '^SUMMARY ', '') | ConvertFrom-Json
  [ordered]@{ tts_first_ms = $tr.first_ms; tts_total_ms = $tr.total_ms; stt_final_after_eoa_s = $sr.wsFlush.finalLatencyS
    stt_rest_wall_s = $sr.rest.wallS; stt_text = $sr.rest.text }
}
function Start-Llm([string]$Log) {
  Start-Process node -ArgumentList @("`"$(Join-Path $PSScriptRoot 'llm.mjs')`"", '--url', $llm, '--file', "`"$CodeFile`"", '--max-tokens', "$MaxTokens") `
    -RedirectStandardOutput $Log -RedirectStandardError "$Log.err" -NoNewWindow -PassThru
}
function Read-Llm([string]$Log) { Get-Content $Log | Where-Object { $_ -like '{"llm"*' } | ConvertFrom-Json }

try {
  $repo = Split-Path (& git -C $PSScriptRoot rev-parse --path-format=absolute --git-common-dir).Trim() -Parent
  if (-not $Clip) { $Clip = Join-Path $repo '.tmp\voices\clips\ref_06s_16k.wav' }
  if (-not $CodeFile) { $CodeFile = Join-Path $scripts 'service\run.ps1' }
  foreach ($f in $Clip, $CodeFile) { if (-not (Test-Path $f)) { throw "missing $f" } }
  $script:ClipDur = [Math]::Round(((Get-Item $Clip).Length - 44) / 32000, 2)
  $out = Join-Path $repo ".tmp\benchmark\$(Get-Date -Format yyyyMMdd-HHmmss)"
  if ($DryRun) {
    "DRYRUN: services $llm $stt $tts; clip $Clip ($script:ClipDur s); code $CodeFile; runs $Runs; max_tokens $MaxTokens"
    "DRYRUN: results -> $out"
    'OK (dry run)'; return
  }
  New-Item -ItemType Directory -Force $out | Out-Null
  $jsonl = Join-Path $out 'results.jsonl'
  foreach ($u in $llm, $stt, $tts) { if ((Invoke-WebRequest -UseBasicParsing -TimeoutSec 10 "$u/health").StatusCode -ne 200) { throw "$u not healthy" } }

  Write-Host 'warming all three'
  $null = Measure-Voice $out 'warm'
  $null = Invoke-RestMethod -Method Post -ContentType 'application/json' "$llm/v1/chat/completions" -Body '{"messages":[{"role":"user","content":"Say OK."}],"max_tokens":5}'
  $vram = Get-Vram
  Write-Host "GPU memory used,total MiB (all three warm): $vram"

  $rows = @()
  for ($i = 1; $i -le $Runs; $i++) {
    $log = Join-Path $out "llm-alone-$i.log"
    $p = Start-Llm $log; $p.WaitForExit()
    $r = [ordered]@{ phase = 'llm-alone'; run = $i } + [ordered]@{}; $l = Read-Llm $log
    $r.gen_tps = $l.gen_tps; $r.prompt_tps = $l.prompt_tps; $r.prompt_n = $l.prompt_n; $r.predicted_n = $l.predicted_n; $r.first_token_ms = $l.first_token_ms
    $rows += [pscustomobject]$r; Write-Host ($r | ConvertTo-Json -Compress)
  }
  for ($i = 1; $i -le $Runs; $i++) {
    Start-Sleep -Seconds 2
    $r = [ordered]@{ phase = 'voice-idle'; run = $i } + (Measure-Voice $out "idle$i")
    $rows += [pscustomobject]$r; Write-Host ($r | ConvertTo-Json -Compress)
  }
  for ($i = 1; $i -le $Runs; $i++) {
    $log = Join-Path $out "llm-load-$i.log"
    $p = Start-Llm $log
    $deadline = (Get-Date).AddSeconds(120)
    while (-not (Select-String -Path $log -Pattern '^GENERATING' -Quiet -ErrorAction SilentlyContinue) -and -not $p.HasExited -and (Get-Date) -lt $deadline) { Start-Sleep -Milliseconds 200 }
    Start-Sleep -Seconds 1
    $r = [ordered]@{ phase = 'voice-under-llm'; run = $i } + (Measure-Voice $out "load$i")
    $r.llm_still_generating = -not $p.HasExited
    $p.WaitForExit(); $l = Read-Llm $log
    $r.gen_tps = $l.gen_tps; $r.prompt_tps = $l.prompt_tps; $r.predicted_n = $l.predicted_n
    $rows += [pscustomobject]$r; Write-Host ($r | ConvertTo-Json -Compress)
  }
  $rows | ForEach-Object { $_ | ConvertTo-Json -Compress } | Set-Content -Encoding UTF8 $jsonl

  $idle = @($rows | Where-Object phase -eq 'voice-idle'); $load = @($rows | Where-Object phase -eq 'voice-under-llm'); $alone = @($rows | Where-Object phase -eq 'llm-alone')
  $fmt = { param($set, $p) $v = @($set | ForEach-Object { $_.$p }); "median $(Get-Median $v) (max $(($v | Measure-Object -Maximum).Maximum))" }
  $md = @("# Combined benchmark $(Split-Path $out -Leaf)", '',
    "Clip $(Split-Path $Clip -Leaf) ($script:ClipDur s); code $(Split-Path $CodeFile -Leaf); max_tokens $MaxTokens; runs $Runs; GPU memory used,total MiB with all three warm: $vram", '',
    '| Metric | Voice idle | Voice during LLM coding generation |', '|---|---|---|',
    "| TTS first audio ms | $(& $fmt $idle 'tts_first_ms') | $(& $fmt $load 'tts_first_ms') |",
    "| STT final after END_OF_AUDIO s | $(& $fmt $idle 'stt_final_after_eoa_s') | $(& $fmt $load 'stt_final_after_eoa_s') |",
    "| STT REST wall s | $(& $fmt $idle 'stt_rest_wall_s') | $(& $fmt $load 'stt_rest_wall_s') |",
    "| LLM generation tok/s | alone: $(& $fmt $alone 'gen_tps') | with voice: $(& $fmt $load 'gen_tps') |",
    "| LLM prompt tok/s | alone: $(& $fmt $alone 'prompt_tps') | with voice: $(& $fmt $load 'prompt_tps') |",
    '', "Overlap held (LLM still generating when the voice probes ended): $(@($load | ForEach-Object llm_still_generating) -join ', ')")
  $md | Set-Content -Encoding UTF8 (Join-Path $out 'summary.md')
  $md | ForEach-Object { Write-Host $_ }
  "results: $out"
  'OK'
} catch { "FAILED: $_"; exit 1 }
