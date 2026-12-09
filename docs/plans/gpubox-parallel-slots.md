# gpubox: parallel slots for the voice model (measurement)

Mode: prototype. Validation: none (measurement only; any config change gets its own plan).

## Owner asks (verbatim)
| # | Ask | Answer |
|---|---|---|
| 1 | "Check it." (can gpubox's model serve several requests at once so a voice turn never waits behind another job?) | Yes. `--parallel 4` does it for +~280 MiB VRAM. See Results. |
| 2 | (secondary) how the voice service trims/compacts long-call history for Qwen | Sliding window of the last 8 turns; no token budget, no compaction. See Context. |

## Current config (measured 2026-12-09 12:3x CT, live service)
`llama-server b13024 -c 32768 -np 1 -ngl 999 --n-cpu-moe 31 -fa on --fit off -ot per_layer_token_embd=CPU --load-mode none --lazy-mode off --reasoning off --spec-type draft-mtp --spec-draft-n-max 2`, host 0.0.0.0:8080. No batch/ubatch or KV-type flags set (defaults). Card 13,698 / 16,376 MiB with STT + TTS resident. Voice /health sessions 0, `/slots` shows one slot, n_ctx 32768.

Callers of :8080: the voice hybrid brain (classification stream per turn + lookups). The 5:30 AM mail sort caller was not found in the command-deck sources: unverified, Skippy to confirm who it is.

## Method
Throwaway llama-server on 127.0.0.1:8090 per slot count (voice LLM service stopped about 10 min, voice idle, sessions 0, restarted and confirmed healthy at 12:52:53 CT; /health ok). `scripts/benchmark/slots-bench.ps1` + `slots_bench.py`. Same flags as the service, `-c 32768` total in every case (`--kv-unified` when np > 1, so slots share the 32k pool; not 32k each). "Voice-like" request: ~700-token persona system prompt + 8 history turns, 60 max tokens, streamed, prefix cache on. Background request: ~1.5k-token coding prompt, 300 tokens, loops. 8 voice requests per cell, so p95 is effectively the worst of 8.

## Results (voice TTFT, seconds)
| slots | solo | + 1 bg | + 3 bg | bg tok/s (alone / with 1 bg / with 3 bg) | card MiB |
|---|---|---|---|---|---|
| 1 (today) | p50 0.20 | p50 7.5, p95 7.65 | p50 23.5, p95 23.8 | 59 / 56 / 56 (serial) | 13,697 |
| 2 | p50 0.21 | p50 0.36, p95 2.4 | p50 14.2, p95 15.0 | 54 / 40 / 26 | 13,797 |
| 4 | p50 0.21 | p50 0.35, p95 1.99 | p50 0.44, p95 5.5 | 58 / 42 / 20 | 13,975 |

- Today, any background job in flight makes a voice turn wait for the whole job (7.5 s for one 300-token job; 23 s behind three queued ones).
- np 4: with 1-3 background jobs the voice turn starts in about 0.35-0.45 s (the first request of a burst sometimes 0.8-2 s, 5.5 s once with three jobs running at the start: prompt processing is shared across slots).
- Cost is speed, not VRAM: the voice reply itself decodes at about 15-24 tok/s while others run (solo 33-39), and background jobs slow to 40 tok/s (one other) or ~20 (three others). Matches the 2026-12-06 finding in GOTCHAS ("splits speed, not adds it"). The model is MoE with experts partly on CPU, so batching gains little aggregate.
- VRAM: np 2 +100 MiB, np 4 +278 MiB over np 1 (card 13,975 of 16,376; still under the 15 GB cap).
- Solo voice latency is unchanged by slot count (0.20-0.21 s).
- MTP speculative decoding stayed on in all runs and nothing failed; not separately checked that it stays effective at np 4.

## Context (secondary ask)
Voice service (`command-deck/src/voice-service/voice_service/hybrid/turns.py`): `HISTORY_TURNS = 8`, a deque of (user, assistant) pairs, prepended to every classification request after the system prompt. No token budget, no summarising. History is therefore bounded (~16 short messages), so a long call does not grow TTFT. Measured at np 1 with cache off: ~860 tok 1.19 s, 1.3k 1.32 s, 2.6k 1.94 s, 4.7k 2.99 s (about 0.9 s per 1k prompt tokens when not cached). With the prefix cache the stable persona + history prefix is reused; once the window is full each turn drops the oldest pair, so history is re-processed each turn (a few hundred tokens, roughly 0.2-0.4 s, consistent with the 0.2 s solo TTFT above). Nothing needs fixing here; a token budget would only matter if replies get long.

## Recommendation
Change `--parallel` from 1 to 4 (`-np 4`, `--kv-unified`, `-c 32768` unchanged) on `local-llm-llm`:
- Voice TTFT while other jobs run: 7.5-23.5 s -> about 0.4 s p50.
- VRAM +~280 MiB (13.7 -> 14.0 GB card).
- Price: while a background job runs, voice replies decode at ~15-24 instead of ~35 tok/s and the background job runs at ~40 tok/s (one other request) or 20 (three others). Because the 5:30 AM sort and lookups are not voice-time-critical, that trade favours voice. Fall back to `-np 2` if you want a smaller change (also fixes the one-background-job case: p50 0.36 s, p95 2.4 s), but it still queues behind 3.
- Not tested: real voice-call audio under np 4 (TTS first audio), long-prompt prefill contention at np 4, and the real mail-sort prompt. Suggest the first apply be watched on one real call. Prefill of a long background prompt does steal GPU time from the voice turn (worst TTFT seen 5.5 s).

The change touches `scripts/service/install.ps1` service args + `serving/start.ps1` default and needs its own plan and a service restart (daily 6:00 AM restart will not carry it unless applied to the service definition). Original flags are restored (service healthy, voice /health ok, sessions 0).
