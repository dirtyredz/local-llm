Validator on Sonnet (claude-sonnet-5-5) · mode compare

**VERDICT: FAIL** — the Target (0 bad of 20 "Skippy here.") is missed: the new cap rendered 2/20 bad (old cap 5/20). It is an improvement, but not the plan's target, and the developer's 0/20 did not reproduce.

Plan: docs/plans/xtts-short-cap.md (## Validation); Before SHA: 89a728a (old `engines/xtts.py`, `git show 89a728a:scripts/voice/tts/engines/xtts.py`); After SHA: 51c73df (live local-llm-tts code, HEAD ea5508c, engine file unchanged since 51c73df)

Ignored input: developer numbers in docs/plans/evidence/ (not read or used). The brief's "8/20 end at the cap" is not mine; I count 7/20 (below).

## Results (20 renders "Skippy here.", 10 each for the other lines; one batch per setting)
bad = transcript words not exactly the line, or dur > 0.6 + 0.12*len(text). cap-hit = dur within 0.04 s of the cap.

| Line | OLD cap: bad | OLD cap-hit | NEW cap: bad | NEW cap-hit |
|---|---|---|---|---|
| "Skippy here." | **5/20** (25%) | 5/20 (all 2.40 s, all babble) | **2/20** (10%) | 7/20 (6 at 1.30 s, 1 at 1.29 s) |
| "Okay." (single-word path, same cap both sides) | 2/10 | 4/10 (0.80 s) | 0/10 | 4/10 (0.80 s) |
| "On it." (old 1.5 s, new 1.0 s) | 4/10 | 4/10 | 1/10 | 3/10 |
| "Got it." (old 1.65 s, new 1.05 s) | 1/10 | 0/10 | 1/10 | 6/10 (1.05 s) |

Per-render rows (dur, ok/BAD, transcript, RMS of last 100 ms, speech end): kept at `C:\local-llm\tmp\val\results.jsonl` on the box and in `.tmp/val/results.jsonl` here (gitignored), WAVs in `.tmp/val/wav/` (and on the box in `C:\local-llm\tmp\val\`).

Target: 0 bad of 20 for "Skippy here."     Claim: new cap fixes short-line babble ("Skippy here." bad-rate down from 4/20 to 0/20).
Median/min-max: not applicable (a rate over one 20-sample batch per SHA). Improvement 5 -> 2 of 20 is only 3 renders on a single batch each; at n=20 that is within plausible sampling noise (the "Okay." line, whose code path is identical both sides, moved 2/10 -> 0/10 on its own). The new-cap result is a real reduction in the 2.4 s runaway (0 renders at 2.4 s) but the target is missed.

The 2 new-cap bad renders, both cap-truncated: #8 "Skippy, heo." (sustained energy 0.07+ through the whole 1.3 s, last-100 ms RMS 0.066) and #13 "Skippy here, I'm-" (continuous energy into the cap, RMS 0.031).

## Clipping check on the "Skippy here." cap-hit renders (7 of 20 new)
Method: transcript plus 100 ms RMS envelope (24 kHz PCM, 20 ms frames, speech = RMS >= 0.012) of each capped render, compared with natural endings of old-cap good renders. Natural speech end in the 15 old-cap good "Skippy here." renders: 0.78-1.14 s (render durations 0.89-1.34 s). New-cap non-capped good renders: speech end 0.70-1.04 s.

| new # | transcript | speech end | RMS last 100 ms | reading |
|---|---|---|---|---|
| 0 | "Skippy here" | 1.14 | 0.001 | natural end, silent tail, not clipped |
| 7 | "Skippy here" | 1.02 | 0.001 | natural end, not clipped |
| 14 | "Skippy here." | 1.26 | 0.030 | words end ~0.9 s, ~0.3 s silence, then babble onset at ~1.2 s; cap cut the babble start, words intact |
| 15 | "Skippy here" | 0.98 | 0.000 | natural end, not clipped |
| 16 | "Skippy here" | 1.20 | 0.004 | slow delivery; energy decays to ~0 by 1.2 s, tail intact |
| 13 | "Skippy here, I'm-" | 1.28 | 0.031 | babble ran straight on after "here"; cap cut the babble (bad, but cap did its job) |
| 8 | "Skippy, heo." | 1.30 | 0.066 | no gap, energy at the cut; second word garbled. Cannot tell clipped vs mis-rendered (same seed cannot be re-rendered); counted bad either way |

Verdict on clipping: **no evidence the cap clips real words** in 6 of 7; 1 of 7 (#8) is indeterminate. No old-cap good render's speech ran past 1.14 s, so a 1.3 s cap trims none of them. The margin is thin (slowest observed natural ending 1.20 s in the new set vs the 1.30 s cap). Same check for the other lines: "On it." capped renders #3 and #6 and "Got it." #3 and #6 had a clean word, silence, then babble onset at ~0.9 s (energy at the cut is the onset of babble, not the word); "Got it." #1 had both bursts complete by ~0.95 s. Natural "Got it." speech ends in the old set were 0.50-0.98 s vs the new 1.05 s cap (margin 0.07 s, thinner than "Skippy here."), with 6/10 renders reaching the cap, so that line is the one to watch.

## Recommended formula change
**No looser formula.** The residual bad renders are babble that starts at about 0.9-1.2 s, before the 1.3 s cap, so loosening (e.g. 0.7 + 0.07 s/char = 1.54 s) would only let more babble through (the old 2.4 s cap produced 5/20 runaways). The cap is not clipping words. If the 0/20 target stays, the remaining fix is not the length cap; an end-of-speech rule would be the candidate (for 2-3 word texts, end the stream after ~0.25-0.3 s of silence once the plausible-end minimum is reached; renders #14, "On it." #3/#6, "Got it." #3/#6 show a clean 0.3-0.6 s gap before the babble). That is a suggestion, not measured. "Got it." (1.05 s) has the thinnest clip margin; do not tighten further.

## Delivery and restore
- Live `local-llm-tts` restored to the live code: service re-started from `C:\local-llm\scripts\voice\tts\server.py` with the unchanged command line (`--checkpoint ...skippy-ft --max-sec-per-char 0.15`). Final voice `/health` = `{"status":"ok","sessions":0,"livekit":true,"stt":true,"tts":true,"model":true}`, TTS `/health` 200, GPU 14.0 GB used (13.9 GB before). llm and stt services untouched.
- Old-cap throwaway server (copy of tts dir with the 89a728a `engines/xtts.py`) ran on 127.0.0.1:8082 while the service was stopped (a second XTTS was not tried; VRAM headroom ~2.5 GB). It was stopped before restore and both processes confirmed exited. voice `/health` sessions was 0 before every line (the script aborts if > 0).
- No tracked repo file was edited; no commit. Throwaway copy left on box: `C:\local-llm\tmp\oldtts\` (copy of the tts dir with the old engine), plus scripts `run.ps1`, `slc.py`, `xtts_old.py` and the `val\` results under `C:\local-llm\tmp\`.

Commands (on gpubox; scripts copied by scp, run with `powershell -NoProfile -ExecutionPolicy Bypass -File C:\local-llm\tmp\run.ps1`):
`run.ps1` ran the NEW batch on the live :8082, then `Stop-Service local-llm-tts`, started the old server (`tts\venv-xtts\Scripts\python.exe -I tmp\oldtts\server.py --engine xtts ... --checkpoint tts\models\skippy-ft --max-sec-per-char 0.15 --port 8082`), ran the OLD batch, then (in `finally`) stopped the old server and `Start-Service local-llm-tts`. Each batch calls `stt\venv\Scripts\python.exe -I tmp\slc.py <port> <tag> "<line>" <n> <cap>`, a parametrised copy of `short_line_check.py` that also saves the WAV and RMS data. A first attempt of the same script failed on a docstring typo in my throwaway copy (SyntaxError before any render, service restored healthy); the reported numbers are from the second, full run (21:03:48-21:05:57 CT).
Environment: gpubox 192.0.2.10, live xtts skippy-ft voice, STT large-v3-turbo, voice sessions 0.
Drift: the plan's recorded baseline was 4/20; my fresh old-cap result was 5/20 (within sampling noise at n=20; no spread recorded).
Not measured: the new/old order was sequential (new then old), not interleaved, because the second XTTS cannot share the GPU; repeat batches and statistical power (one 20-sample batch per setting); installed voice-agent end-to-end latency/quality; whether sampling seeds are matched (they are not); "Okay." is single-word-path identical code on both sides, so its movement (2/10 -> 0/10) is noise and indicates the noise floor of this metric is about +/-2 renders per 10.

## Round 2 (3927029)

Validator on Opus (claude-opus-5-5) · mode compare (candidate only; baseline reused)

**VERDICT: FAIL** — "Skippy here." rendered 2/30 bad on the candidate (target 0/30); no regression on any other line and no clipped words, but the two residual failures are babble that runs on with no silence gap, which the new end-of-speech rule cannot see.

Plan: docs/plans/xtts-short-cap.md (## Validation, ## Round 2); Before SHA: 89a728ab1cb60b5525e315a07c7686e346cb49c5 (numbers reused from the section above, not re-measured); After SHA: 3927029ec553ba251e9b5c9c30c1931d066b6d7d (live `local-llm-tts`: box `engines/xtts.py` SHA-1 A8E8743F... = repo HEAD file; service processes started 21:08:21 CT, file written 21:08:19 CT).

Ignored input: docs/plans/evidence/xtts-short-cap-round2-developer.txt and the developer numbers quoted in the plan's Round 2 section (not used).

### Results (bad = transcript words not exactly the line, or dur > 0.6 + 0.12*len(text))

| Line | Before 89a728a (old cap) | Cap-only 51c73df | **After 3927029** | cap-hit (after) | dur min / median / max (after) |
|---|---|---|---|---|---|
| "Skippy here." | 5/20 (25%) | 2/20 (10%) | **2/30 (6.7%)** | 10/30 at 1.30 s | 0.875 / 1.12 / 1.30 |
| "On it." | 4/10 | 1/10 | **0/15** | 0/15 | 0.38 / 0.54 / 0.93 |
| "Got it." | 1/10 | 1/10 | **0/15** | 2/15 | 0.54 / 0.83 / 1.05 |
| "Hello there, boss." | not measured | not measured | **0/10** | 0/10 (cap 1.60) | 1.01 / 1.15 / 1.39 |
| "Good morning, Skippy." | not measured | not measured | **0/10** | 1/10 (cap 1.75) | 1.06 / 1.43 / 1.75 |
| "Okay." (one-word path, control) | 2/10 | 0/10 | **0/10** | 4/10 at 0.80 s | 0.50 / 0.68 / 0.80 |

The two bad "Skippy here." renders, both at the 1.30 s cap with energy at the cut: round2 #1 "Skippy here, so what?" (last-100 ms RMS 0.081, speech to 1.28 s) and round3 #5 "Skippy here, huh?" (RMS 0.056, speech to 1.30 s). Neither had a >= 0.25 s silence after the words, so the silence rule never fired and only the cap stopped them. Of the 10 cap-hit renders, the other 8 transcribed correctly (5 with a silent or near-silent tail, speech ending 1.12-1.22 s; 3 with energy at the cut but a correct transcript, i.e. babble onset or a slow ending trimmed).

Rate: 2/30 is within noise of the cap-only build's 2/20 (n is small; the round-1 control line moved 2/10 -> 0/10 with identical code). The end-of-speech rule clearly helps the 2-word lines with a gap ("On it." 4/10 -> 0/15, cap-hits 3/10 -> 0/15 vs cap-only) but does not remove the no-gap runaway on "Skippy here.".

### Clipping check (all lines)
- Transcripts: all 20 three-word renders contain every word in order ("Hello there boss" once without the comma, counted ok); no render of any line lost a word. No three-word render ended before 1.0 s (shortest 1.013 s).
- RMS envelope (20 ms frames, 24 kHz, speech = RMS >= 0.012) on every render ending before 1.0 s (47 renders: 9 "Skippy here.", 15 "On it.", 13 "Got it.", 10 "Okay."). Guard-ended renders end on a decaying envelope: last frame / peak 0.02-0.21, last frame 0.013-0.042, the final 3-6 frames falling monotonically (e.g. "Skippy here." 0.078 0.062 0.043 0.038 0.027 0.014). That matches the natural word endings measured in the round-1 old-cap good renders (last/peak 0.07-0.18 at the word end, e.g. 0.084 0.058 0.065 0.061 0.045 0.016). The rest end in true silence. The two-burst "On it."/"Got it." shape (word, ~60 ms gap, final "t" burst) is present and complete in every short render, same as old-cap natural renders. Verdict: **no evidence of mid-line or word-tail clipping.**

Target: "Skippy here." 0 bad of 30 and no regression elsewhere.     Claim: the 2-3 word end-of-speech rule removes the residual short-line babble.
Commands (gpubox, scripts copied by scp, run with `powershell -NoProfile -ExecutionPolicy Bypass -File C:\local-llm\tmp\run2.ps1`): `run2.ps1` checks the engine hash and service processes, writes `tmp\slc2.py` (the round-1 `slc.py` with output dir `tmp\val2`), then 5 interleaved rounds, each: voice `/health` sessions == 0 check, then `stt\venv\Scripts\python.exe -I tmp\slc2.py 8082 r2round<r> "<line>" <n> <cap>` for "Skippy here." x6 (cap 1.3), "On it." x3 (1.0), "Got it." x3 (1.05), "Hello there, boss." x2 (1.6), "Good morning, Skippy." x2 (1.75), "Okay." x2 (0.8). `slc2.py` also re-checks sessions == 0 before every render. Envelope analysis: `stt\venv\Scripts\python.exe -I tmp\env2.py`. Ran 21:11:17-21:12:35 CT, no aborts; sessions 0 throughout.
Environment: gpubox 192.0.2.10, live `local-llm-tts` (xtts skippy-ft, `--max-sec-per-char 0.15`) on :8082, STT large-v3-turbo on :8081; no service stopped, restarted or modified; old-engine throwaway `tmp\oldtts\` untouched.
Order: interleaved by line within each of 5 rounds (cheap, so done).
Drift: none measurable (baseline reused, not re-run).
Not measured: before-side numbers for the two 3-word lines (none exist on 89a728a, so "no regression" there means 0/20 bad and no clipping, not a comparison); repeat batches / statistical power (one 30-sample batch); end-to-end voice-agent behaviour.
Raw rows: box `C:\local-llm\tmp\val2\results.jsonl` + WAVs (kept: run failed target), copy at `.tmp/val2/results.jsonl` and log `.tmp/val2/run2.log` (gitignored). Throwaway scripts left on box: `tmp\run2.ps1`, `tmp\slc2.py`, `tmp\env2.py`.
Attribution of the 2 failures: product (model babble with no pause; the measuring script and STT are unchanged from round 1 and transcribe the extra words plainly).
