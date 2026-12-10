Validator on Opus (claude-opus-5-5, effort as dispatched) · mode compare

VERDICT: PASS - live np 4 service gives voice TTFT p50 0.36 s with 1 background request and 0.47/0.50 s with 3 (baseline 7.5 s / 23.5 s), solo unchanged at ~0.20 s, card 14,195 MiB.

Plan: docs/plans/gpubox-np4-apply.md (## Validation), baseline table from docs/plans/gpubox-parallel-slots.md; Before SHA: np 1 config of the parent plan (89a728a era, numbers reused per the plan, not re-measured: live voice service); After SHA: 57ccac2b4d4af010e6dd2101ec988ce0a8f8ceb3

| Config | scenario | runs (p50 each) | median | min-max |
|---|---|---|---|---|
| np 1 (parent plan, reused) | solo | 0.20 | 0.20 | n/a |
| np 1 (parent plan, reused) | voice + 1 bg | 7.5 (p95 7.65) | 7.5 | n/a |
| np 1 (parent plan, reused) | voice + 3 bg | 23.5 (p95 23.8) | 23.5 | n/a |
| HEAD np 4 (live) | solo | 0.194, 0.197 | 0.196 | 0.194-0.197 |
| HEAD np 4 (live) | voice + 1 bg | 0.36, 0.36 | 0.36 | 0.36-0.36 |
| HEAD np 4 (live) | voice + 3 bg | 0.47, 0.50 | 0.485 | 0.47-0.50 |

Per-request TTFT (s), 8 voice requests per cell:
- run 1 voice+1bg: 0.68, 0.31, 0.34, 0.30, 0.32, 0.37, 2.28, 0.36 (p95 2.28)
- run 2 voice+1bg: 0.69, 0.32, 0.36, 0.33, 0.33, 0.37, 2.52, 0.32 (p95 2.52)
- run 1 voice+3bg: 5.47, 0.45, 0.54, 0.39, 0.47, 0.43, 0.45, 2.40 (p95 5.47)
- run 2 voice+3bg: 5.49, 0.43, 0.43, 0.50, 0.52, 0.39, 0.49, 4.13 (p95 5.49)
- Worst per-request TTFT seen: 5.49 s (voice+3bg, first request of the burst, while three background prompts prefill). Same shape as the parent plan's np 4 row (p95 5.5).
- Decode under load: voice ~25-27 tok/s with 1 bg, ~15 tok/s with 3 bg; background 44.5 tok/s (1 other) / 20-22 tok/s (3).

Target: p50 <= 0.6 s with 1 and 3 background requests, solo ~0.2 s, card <= 15 GB.     Claim: -np 4 (--kv-unified, -c 32768) cuts voice TTFT under background load from 7.5-23.5 s to ~0.4 s p50.
Result vs target: met in every run; improvement (7.1 s and 23 s) far exceeds the run spread (<= 0.03 s).

Checks:
- Live command line (Win32_Process, pid 11720, started 02:06:11 CT): `... --port 8080 -c 32768 -np 4 ... --kv-unified --spec-type draft-mtp --spec-draft-n-max 2`.
- /slots: 4 slots, n_ctx 32768 each (unified pool).
- nvidia-smi: 14,195 / 16,376 MiB before and after both runs (<= 15 GB cap: 15,360 MiB).
- Voice /health sessions = 0 immediately before each run and after each run (02:11:29, 02:12:49, 02:12:49, 02:14:10 CT).
- Persistence: box C:\local-llm\scripts\service\run.ps1 SHA-256 654C73E0...1E35 equals the repo HEAD file; it carries `Parallel = 4`. WinSW local-llm-llm.xml runs `powershell -File C:\local-llm\scripts\service\run.ps1 -Service llm`, StartMode Automatic. scripts/service/daily-restart.ps1 reboots the box (`shutdown /r /t 30`) and the services come back from that config, so the 6 AM restart keeps -np 4.
- Service pid 11720 unchanged after the runs; no bench process left running.

Commands (on gpubox via `ssh user@192.0.2.10`, scripts copied by scp, run with `powershell -File`):
1. check script: Win32_Process llama-server command line, GET :8080/slots, nvidia-smi, GET :4390/health, Get-FileHash run.ps1, Win32_Service + WinSW xml.
2. per run (x2, back to back): GET :4390/health (abort unless sessions == 0), then `C:\local-llm\stt\venv\Scripts\python.exe C:\local-llm\scripts\benchmark\slots_bench.py 8080 np4val-run<N> C:\local-llm\tmp\np4val-run<N>.jsonl`, nvidia-smi, health again.
Raw output: C:\local-llm\tmp\np4val-run1.jsonl, np4val-run2.jsonl on the box.

Environment: gpubox (192.0.2.10), live local-llm-llm service (llama-server b13024, Qwen4-35B-A3B UD-IQ4_NL), STT + TTS resident, voice idle; no service, flag or file changed.
Drift: card is 14,195 MiB vs 13,975 MiB in the parent plan's np 4 throwaway row (+220 MiB; live service with its own warm state), still under the cap. TTFT matches the parent np 4 row (0.35/0.44 p50).
Not measured: np 1 not re-run on this date (baseline reused per plan); real voice-call audio/TTS first-audio under np 4; long real mail-sort prompt contention; MTP acceptance rate at np 4. Two runs per config instead of 3 (brief specified two back-to-back runs on the live service).
Ignored input: none handed in; the developer's live-run numbers mentioned in the brief were not read or used.
