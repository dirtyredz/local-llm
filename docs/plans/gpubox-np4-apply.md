# Apply --parallel 4 on gpubox (light)

Mode: prototype. Parent measurement plan: docs/plans/gpubox-parallel-slots.md.

## Owner asks (verbatim, relayed by Skippy 2026-12-10 ~2:05 AM CT)
| # | Ask | Evidence |
|---|---|---|
| 1 | "GO on -np 4 parallel slots on gpubox, per docs/plans/gpubox-parallel-slots.md." | `Parallel = 4` in scripts/service/run.ps1 service Args (start.ps1 adds --kv-unified); live process shows `-np 4`, /slots 4 slots |
| 2 | "Apply it so it survives the 6 AM daily restart" | Set in the service entry script, not a one-off launch; the daily restart goes through run.ps1 |
| 3 | "Afterward, check voice latency and Qwen context trimming against the plan's numbers." | Validation below; context window is voice-side (8 turns) and slot-independent, solo TTFT unchanged |
| 4 | "Keep it light: one quick before/after check, no soak. If trimming or latency regresses, revert to -np 1" | Revert = `Parallel = 1` in run.ps1 + restart local-llm-llm |

## Validation
Metric: voice-like request TTFT p50 with 0/1/3 background requests (scripts/benchmark/slots_bench.py, voice sessions 0). Baseline (np 1, same script, pre-change config): 0.20 s / 7.5 s / 23.5 s. Target (from the parent plan's np 4 row): <= 0.6 s p50 with 1 and 3 background requests, solo unchanged (~0.2 s), card <= 15 GB. Independent compare by the validator against HEAD; baseline reused from the parent plan's table (a revert to np 1 is not repeated: live voice service).
