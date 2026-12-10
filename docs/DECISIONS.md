# DECISIONS

## 2026-12-06 — S1: llama-server + Qwen4-35B-A3B, voice-sized, LAN-only

- **Stack:** llama.cpp `llama-server`, pinned release `b13024` (Windows CUDA 12.4 zip + cudart zip, SHA-256 pinned in `scripts/serving/install.ps1`). CUDA 12.4 rather than 13.5 because the box's driver 560.94 supports CUDA 12.6. Ollama dropped: no per-layer expert offload control.
- **Model:** `unsloth/Qwen4-35B-A3B-GGUF` `UD-IQ4_NL` pinned to HF commit `85a5118` (fallback `UD-IQ3_XXS`, same engram table). Experts of the first N layers stay in system RAM (`--n-cpu-moe N`); everything else on the GPU.
- **Role:** after the 2026-12-06 priority changes the brain stays Claude; this endpoint is an optional fast-path/fallback. So S1 does no latency tuning: N is chosen to leave ~6-7 GB VRAM for STT (8081) and TTS (8082), not to maximise speed.
- **Voice profile:** thinking off, 1 slot, ctx 8192, MTP speculative decoding depth 2 (the pinned build lists `draft-mtp`), model fully resident (`--load-mode none --lazy-mode off`), Qwen's non-thinking sampling.
- **Network:** port 8080, firewall allow only from 192.0.2.0/24 to 192.0.2.10; no auth (trusted LAN). Bound to `127.0.0.1,192.0.2.10` only.
- **Not done on purpose:** no "Nvidia FP16 unlock", no driver install or driver-setting change (CUDA sysmem fallback left at default), no boot service yet (S3).
- **Untried speed lever for S2:** `--moe-cache-mib` (GPU cache for RAM-resident experts; Unsloth reports ~2x decode on 16 GB cards). It spends VRAM, so it competes with the STT/TTS budget.
- **Measured 2026-12-06 (N=30, UD-IQ4_NL, ctx 8192, MTP on), from devpc over Wi-Fi:** warm first content 115-119 ms on a short voice prompt (cold first request 776 ms); decode 42-55 tok/s (MTP accepted ~50-65% of drafted tokens); prompt 52-59 tok/s on ~20-token prompts. llama-server dedicated VRAM 8.6 GB (Windows perf counter; nvidia-smi shows N/A per process under WDDM), card total 13.9/16.4 GB with STT (1.95 GB) and TTS (2.95 GB) also resident; process RAM ~34 GB (RAM-side experts + engram table). Load to ready: ~10 s.

## 2026-12-06 — S2: Skippy voice reference, LLM bind

- **Voice reference:** kept the S1c 12.2 s file after measuring 9 candidates (README "Skippy reference pick"): highest clone similarity (0.715 vs 0.676-0.700), 0-0.8% STT WER, ~180 ms first audio. Pick by measurement, owner A/B later on the top-3 samples.
- **LLM bind `0.0.0.0`** (run.ps1 and the manual rollback in uninstall.ps1), so tailnet clients reach 8080. Exposure stays firewall-scoped: `local-llm TCP 8080` (LAN, local 192.0.2.10) + `local-llm tailnet` (100.64.0.0/10), plus Tailscale's own `Tailscale-In` (tailnet IPs only, see GOTCHAS). Deployed 2026-12-06: listens on 0.0.0.0:8080, streamed completions answered from devpc on 192.0.2.10 and 192.0.2.30; firewall rules unchanged.
- **Queue vs yield: queue stays the default** (no gate built). Measured: during a coding generation TTS first audio median 505 ms (max 698) vs 248 idle, STT final unchanged (~0.44 s), LLM -12% tok/s. A yield gate is needed only if coding and voice overlap in practice, and then must cancel/resume the in-flight generation, not just hold new requests (README "Combined benchmark").
- **TTS idle penalty: keep-warm every 5 s with full synthesis + GPU graphics clock floor 1500 MHz** (`gpu-clock.ps1`, SYSTEM startup task). Measured (README "TTS first audio after idle"): client median 382 -> 227 ms, server 297-469 -> 156-391 ms. Costs ~20-25 W idle and a rare ~150 ms wait when a request lands on a keep-warm. Chosen over driver-global power settings (left untouched) because it is scoped to one command and undone by `gpu-clock.ps1 -Undo`. A box-local Windows startup task (not a Command Deck schedule): it is a boot-time device setting like the WinSW services, not a recurring job.

## 2026-12-06 — S3: boot services with WinSW as LocalService

- **Wrapper:** WinSW v2.12.0 (stable, self-contained x64 exe, SHA-256 pinned in `scripts/service/install.ps1`), one copy per service. Chosen over a Task Scheduler "At startup" task for SCM restart-on-failure and size-rolled logs.
- **Identity:** `NT AUTHORITY\LocalService`. Torch and llama.cpp reach the RTX 4080 under it (session 0, WDDM), so no user account or stored password is needed. LocalSystem works too (`-Identity LocalSystem`) but has more rights than the servers need.
- **Load order at boot:** all three are delayed-auto; `run.ps1` makes TTS wait for STT `/health` and the LLM wait for TTS `/health` (600 s cap, then start anyway), so model loads don't overlap on the shared 16 GB.
- **Restarts:** 3 per hour (10 s delay), then stop: a broken install should not loop forever.
- **Same flags as the manual launch:** the services call the existing `start.ps1` files; the LLM stays bound to `127.0.0.1,192.0.2.10` (so the tailnet rule reaches 8081/8082, not 8080).
- _Superseded 2026-12-06 (S2):_ the LLM now binds `0.0.0.0` so the tailnet reaches 8080 too; see the S2 entry.
- **TTS keep-warm in `server.py`** (not a sidecar): it already owns the GPU lock, so the warm-up is skipped while a request synthesises; a request arriving mid-warm-up makes the warm-up stop after its current chunk (`waiting` counter), so it waits for at most one chunk; synths over 2 s are logged (12-10: a slow GPU night made warm-ups take ~4 s and delayed a greeting up to 8.6 s).

## 2026-12-06 — S1d: one LLM for coding and voice

- **Profile:** ctx 32768 (was 8192), `--n-cpu-moe 31` (was 30), 1 slot, thinking off, MTP on, `--moe-cache-mib` off; same in `start.ps1` defaults and the `local-llm-llm` service args. LLM 8.9 GB VRAM (inside the ~9 GB budget), card 13.7 GB with STT + TTS warm (under the 15 GB cap). Sweep table: README "Coding endpoint".
- **Why 31 at 32k, not 30 at 32k:** 30 is ~3% faster but 9.36 GB, over the LLM budget; coding needs the context more than the 2 tok/s. Context is cheap on this hybrid model (16k -> 32k: +564 MiB).
- **`--moe-cache-mib` off:** measured 20% slower decode at 512 MiB.
- **Slots (2026-12-10): 4, unified KV (was 1).** Owner GO from docs/plans/gpubox-parallel-slots.md: voice TTFT while 1-3 background requests run 7.5-23.5 s -> 0.33-0.51 s p50 (live re-check: solo 0.20 s, +1 bg 0.33 s, +3 bg 0.51 s); cost: card 14.06 GB (+~0.36), voice decode 12-23 tok/s while others run, bg 43/21. Set in `scripts/service/run.ps1` (service args), so the 6 AM restart keeps it; revert = `Parallel = 1`.
- **Thinking off by default for coding clients:** off answered a coding question in 5.6 s; on exhausted 4000 tokens without an answer. Clients can opt in per request.
- **Tool calling:** OpenAI `tools`/`tool_calls` work with the build's default Jinja template; no flag added.
- **Clients:** OpenAI-compatible ones (Continue, Aider, opencode, OpenAI SDKs). Claude Code not supported even though llama-server answers `/v1/messages` (untested; its prompt would eat much of the 32k).
- **S6 fine-tunes XTTS-v2, not F5 (2026-12-06):** F5 clones closer but its first audio is ~1 s vs ~180 ms, so it cannot be the live voice-call engine. Training runs in a bounded window with the LLM and TTS stopped (needs ~13 GiB of the 16 GiB card).
