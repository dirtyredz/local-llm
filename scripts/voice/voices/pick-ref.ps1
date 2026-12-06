<#
.SYNOPSIS
  Pick the XTTS 'skippy' voice reference on the box by measurement (run on devpc, any directory).
.DESCRIPTION
  Candidates come from <repo>\.tmp\voices\manifest.json (ref_06s/10s/20s, ft_NNN) plus 'temp' (the
  S1c temporary clip, .tmp\tts-ref\temp_ref.wav + ref.txt). For each candidate:
    1. clip check: STT transcript of the clip vs its manifest transcript (word error rate);
    2. install it as C:\local-llm\voices\skippy\ref.wav + ref.txt, Restart-Service local-llm-tts, wait /health;
    3. scripts\voice\tts\probe.mjs: 3 fixed sentences x -Runs, first-audio latency + STT round-trip WER.
  Then scores every clip and output on the box (scripts\voice\voices\score_refs.py: XTTS speaker-encoder
  cosine vs the comparison set, clip gap level) and ranks: similarity (outputs >= 3 s; candidates within
  -SimBand of the best tie), then 10-20 s clips first, then WER, then median first audio. Candidates
  whose clip fails the single-speaker/no-music check (clip WER > 0.2, pause floor > -40 dBFS, or clip set
  similarity > 0.1 below the median) are not eligible.
  Leaves: the winner installed (old clip kept once as ref-temp.wav/.txt), top-3 samples in
  C:\local-llm\tts\samples\refpick\ and <repo>\.tmp\tts-samples\refpick\ with README.md + results.json.
  Audio stays out of git. -DryRun prints the plan only.
#>
[CmdletBinding()]
param(
  [string[]]$Candidates = @('temp', 'ref_06s', 'ref_10s', 'ref_20s', 'ft_003', 'ft_009', 'ft_013', 'ft_014', 'ft_020'),
  [int]$Runs = 3,
  [double]$SimBand = 0.01,
  [string]$Box = 'user@192.0.2.10',
  [string]$Key = "$HOME\.ssh\id_ed25519",
  [string]$TtsUrl = 'http://192.0.2.10:8082',
  [string]$SttUrl = 'http://192.0.2.10:8081',
  [switch]$NoInstall,
  [switch]$DryRun
)
$ErrorActionPreference = 'Stop'
$BoxRoot = 'C:\local-llm'

function Invoke-Box([string]$Command) {
  $prev = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
  try { $o = & ssh -i $Key -o ConnectTimeout=15 -o LogLevel=ERROR $Box $Command 2>&1; if ($LASTEXITCODE) { throw "ssh failed ($LASTEXITCODE): $o" }; return $o }
  finally { $ErrorActionPreference = $prev }
}
function Send-Box([string[]]$Local, [string]$Remote) {
  $prev = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
  try { $o = & scp -i $Key -o LogLevel=ERROR -r @Local "${Box}:$($Remote -replace '\\','/')" 2>&1; if ($LASTEXITCODE) { throw "scp failed: $o" } }
  finally { $ErrorActionPreference = $prev }
}
function Get-Words([string]$s) { @(($s.ToLower() -replace "[^a-z0-9' ]+", ' ').Split(' ', [StringSplitOptions]::RemoveEmptyEntries)) }
function Get-Wer([string]$Ref, [string]$Hyp) {
  $r = Get-Words $Ref; $h = Get-Words $Hyp
  $prev = 0..$h.Count
  for ($i = 1; $i -le $r.Count; $i++) {
    $cur = @($i) + (1..[Math]::Max(1, $h.Count) | ForEach-Object { 0 })
    for ($j = 1; $j -le $h.Count; $j++) { $cur[$j] = [Math]::Min([Math]::Min($prev[$j] + 1, $cur[$j - 1] + 1), $prev[$j - 1] + [int]($r[$i - 1] -ne $h[$j - 1])) }
    $prev = $cur
  }
  [Math]::Round($prev[$h.Count] / [Math]::Max(1, $r.Count), 3)
}
function Get-Median([double[]]$x) { $s = @($x | Sort-Object); if (-not $s) { return $null }; $s[[int][Math]::Floor($s.Count / 2)] }

try {
  $Candidates = @($Candidates | ForEach-Object { $_ -split ',' } | Where-Object { $_ })   # -File passes "a,b" as one string
  $repo =Split-Path (& git -C $PSScriptRoot rev-parse --path-format=absolute --git-common-dir).Trim() -Parent
  $voices = Join-Path $repo '.tmp\voices'
  $work = Join-Path $repo '.tmp\refpick'
  $samples = Join-Path $repo '.tmp\tts-samples\refpick'
  $manifest = Get-Content (Join-Path $voices 'manifest.json') -Raw | ConvertFrom-Json
  $all = [ordered]@{ temp = @{ clip = Join-Path $repo '.tmp\tts-ref\temp_ref.wav'; text = (Get-Content (Join-Path $repo '.tmp\tts-ref\ref.txt') -Raw).Trim() } }
  foreach ($p in $manifest.reference_sets.PSObject.Properties) { $all[$p.Name] = @{ clip = Join-Path $voices $p.Value.clip; text = $p.Value.transcript } }
  foreach ($f in $manifest.finetune_set) { $n = [IO.Path]::GetFileNameWithoutExtension($f.clip) -replace '_24k$', ''; $all[$n] = @{ clip = Join-Path $voices $f.clip; text = $f.transcript } }
  foreach ($c in $Candidates) { if (-not $all.Contains($c)) { throw "unknown candidate $c (have $($all.Keys -join ', '))" } }
  if ($DryRun) {
    "DRYRUN: candidates $($Candidates -join ', '); set = $($all.Count) clips; runs $Runs"
    "DRYRUN: per candidate: STT clip check, install as $BoxRoot\voices\skippy\ref.wav, Restart-Service local-llm-tts, probe.mjs -> $work\out"
    "DRYRUN: score on box ($BoxRoot\tts\refpick), install winner unless -NoInstall, samples -> $samples"
    'OK (dry run)'; return
  }

  # Stage the comparison set on the box (24 kHz mono) and keep the previous file once.
  $stage = Join-Path $work 'clips'; New-Item -ItemType Directory -Force $stage, (Join-Path $work 'out') | Out-Null
  Get-ChildItem (Join-Path $work 'out') -File -ErrorAction SilentlyContinue | Remove-Item
  foreach ($k in $all.Keys) { Copy-Item $all[$k].clip (Join-Path $stage "$k.wav") -Force }
  Invoke-Box "New-Item -ItemType Directory -Force $BoxRoot\tts\refpick\clips,$BoxRoot\tts\refpick\out,$BoxRoot\tts\samples\refpick,$BoxRoot\scripts\voice\voices | Out-Null; Remove-Item $BoxRoot\tts\refpick\out\* -ErrorAction SilentlyContinue; `$d='$BoxRoot\voices\skippy'; if (-not (Test-Path `$d\ref-temp.wav)) { Copy-Item `$d\ref.wav `$d\ref-temp.wav; Copy-Item `$d\ref.txt `$d\ref-temp.txt }" | Out-Null
  Send-Box @(Get-ChildItem $stage -Filter *.wav | ForEach-Object FullName) "$BoxRoot\tts\refpick\clips\"
  Send-Box @(Join-Path $PSScriptRoot 'score_refs.py') "$BoxRoot\scripts\voice\voices\score_refs.py"

  $rows = [ordered]@{}
  foreach ($c in $Candidates) {
    $clip = Join-Path $stage "$c.wav"; $c16 = Join-Path $work "$c.16k.wav"
    & ffmpeg -hide_banner -loglevel error -y -i $clip -ac 1 -ar 16000 $c16; if ($LASTEXITCODE) { throw 'ffmpeg failed' }
    $heard = ((& curl.exe -s -F "file=@$c16;type=audio/wav" -F model=whisper "$SttUrl/v1/audio/transcriptions") | ConvertFrom-Json).text
    $dur = [Math]::Round(((Get-Item $clip).Length - 44) / 48000, 1)
    Write-Host "== $c ($dur s) clip STT WER $(Get-Wer $all[$c].text $heard)"
    $txt = ($all[$c].text -replace "'", "''")
    Invoke-Box "Copy-Item $BoxRoot\tts\refpick\clips\$c.wav $BoxRoot\voices\skippy\ref.wav -Force; [IO.File]::WriteAllText('$BoxRoot\voices\skippy\ref.txt', '$txt'); Restart-Service local-llm-tts" | Out-Null
    $deadline = (Get-Date).AddSeconds(180)
    do { Start-Sleep 3; $ok = try { (Invoke-WebRequest -UseBasicParsing -TimeoutSec 5 "$TtsUrl/health").StatusCode -eq 200 } catch { $false } } until ($ok -or (Get-Date) -gt $deadline)
    if (-not $ok) { throw "TTS not healthy after installing $c" }
    $probe = & node (Join-Path $PSScriptRoot '..\tts\probe.mjs') --url $TtsUrl --stt $SttUrl --runs $Runs --tag $c --out (Join-Path $work 'out')
    if ($LASTEXITCODE) { throw "probe failed for $c" }
    $pr = @($probe | Where-Object { $_ -like '{"run"*' } | ConvertFrom-Json)
    $rows[$c] = [ordered]@{ candidate = $c; clip_s = $dur; clip_wer = Get-Wer $all[$c].text $heard; clip_heard = $heard
      first_ms_median = Get-Median ($pr | ForEach-Object first_ms); first_ms_max = ($pr | Measure-Object first_ms -Maximum).Maximum
      out_wer_mean = [Math]::Round(($pr | Measure-Object wer -Average).Average, 3) }
    Write-Host ($rows[$c] | ConvertTo-Json -Compress)
  }

  Send-Box @(Get-ChildItem (Join-Path $work 'out') -Filter *.wav | Where-Object Name -notlike '*.16k.wav' | ForEach-Object FullName) "$BoxRoot\tts\refpick\out\"
  Invoke-Box "& $BoxRoot\tts\venv-xtts\Scripts\python.exe -I $BoxRoot\scripts\voice\voices\score_refs.py --model-dir $BoxRoot\tts\models\XTTS-v2 --clips $BoxRoot\tts\refpick\clips --outputs $BoxRoot\tts\refpick\out --json $BoxRoot\tts\refpick\scores.json 2>&1 | Out-Null; Get-Content -Raw $BoxRoot\tts\refpick\scores.json" | Out-Null
  $scores = (Invoke-Box "Get-Content -Raw $BoxRoot\tts\refpick\scores.json") -join "`n" | ConvertFrom-Json
  $setMedian = Get-Median ($scores.clips.PSObject.Properties | ForEach-Object { $_.Value.set_sim })
  foreach ($c in $Candidates) {
    $outs = @($scores.outputs.PSObject.Properties | Where-Object { $_.Value.candidate -eq $c -and $_.Value.audio_s -ge 3 } | ForEach-Object { $_.Value.set_sim })
    $r = $rows[$c]
    $r.out_sim = [Math]::Round(($outs | Measure-Object -Average).Average, 4)
    $r.clip_set_sim = $scores.clips.$c.set_sim; $r.clip_floor_db = $scores.clips.$c.floor_db
    $r.eligible = ($r.clip_wer -le 0.2) -and ($r.clip_floor_db -le -40) -and ($r.clip_set_sim -ge $setMedian - 0.1)
  }
  $objs = @($Candidates | ForEach-Object { [pscustomobject]$rows[$_] })
  $eligible = @($objs | Where-Object eligible)
  if (-not $eligible) { throw 'no eligible candidate' }
  $best = ($eligible | Measure-Object out_sim -Maximum).Maximum
  $ranked = @($eligible | Sort-Object @{ e = { [Math]::Floor(($best - $_.out_sim) / $SimBand) } }, @{ e = { -not ($_.clip_s -ge 10 -and $_.clip_s -le 20) } }, out_wer_mean, first_ms_median, @{ e = { -$_.out_sim } })
  $ranked += @($objs | Where-Object { -not $_.eligible })
  $winner = $ranked[0].candidate
  Write-Host "winner: $winner"

  New-Item -ItemType Directory -Force $samples | Out-Null
  Get-ChildItem $samples -File | Remove-Item
  $top = @($ranked | Select-Object -First 3 | ForEach-Object candidate)
  foreach ($c in $top) { Get-ChildItem (Join-Path $work 'out') -Filter "$c-s*-r1.wav" | Copy-Item -Destination $samples }
  Invoke-Box "Remove-Item $BoxRoot\tts\samples\refpick\* -ErrorAction SilentlyContinue; foreach (`$c in '$($top -join "','")') { Copy-Item $BoxRoot\tts\refpick\out\`$c-s*-r1.wav $BoxRoot\tts\samples\refpick\ }" | Out-Null
  $ranked | ConvertTo-Json -Depth 4 | Set-Content -Encoding UTF8 (Join-Path $samples 'results.json')
  $md = @("# Skippy reference pick ($(Get-Date -Format yyyy-MM-dd))", '',
    "Winner: **$winner**. Similarity = $($scores.method) (outputs >= 3 s). Set median clip similarity $setMedian.",
    'Samples: <candidate>-s<sentence>-r1.wav for the top 3.', '',
    '| Rank | Candidate | Clip s | Output sim | Output WER | First audio median / max ms | Clip WER | Clip set sim | Gap floor dB | Eligible |',
    '|---|---|---|---|---|---|---|---|---|---|')
  $i = 0; foreach ($r in $ranked) { $i++; $md += "| $i | $($r.candidate) | $($r.clip_s) | $($r.out_sim) | $($r.out_wer_mean) | $($r.first_ms_median) / $($r.first_ms_max) | $($r.clip_wer) | $($r.clip_set_sim) | $($r.clip_floor_db) | $($r.eligible) |" }
  $md | Set-Content -Encoding UTF8 (Join-Path $samples 'README.md')
  $md | ForEach-Object { Write-Host $_ }

  if (-not $NoInstall) {
    $txt = ($all[$winner].text -replace "'", "''")
    Invoke-Box "Copy-Item $BoxRoot\tts\refpick\clips\$winner.wav $BoxRoot\voices\skippy\ref.wav -Force; [IO.File]::WriteAllText('$BoxRoot\voices\skippy\ref.txt', '$txt'); Restart-Service local-llm-tts" | Out-Null
    Write-Host "installed $winner as the skippy reference (previous clip kept as ref-temp.wav)"
  }
  'OK'
} catch { "FAILED: $_"; exit 1 }
