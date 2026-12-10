# local-llm

Sets up and runs the household local-LLM host: the GPU box **gpubox-os** (192.0.2.10).
It serves an OpenAI-compatible LLM endpoint on the LAN. Priority (2026-12-06): the voice stack's
STT + TTS come first; this LLM is an optional fast-path/fallback brain (Claude stays the brain), so
it is sized to leave GPU room for STT (port 8081) and TTS (port 8082).

- Hardware: i9-13900K, 128 GB RAM, RTX 4080 16 GB (driver 560.94, CUDA 12.6), Samsung 990 PRO 2 TB, Windows 10 Home 22H2 (19045), Wi-Fi (Intel AX211).
- Access from devpc: `ssh user@192.0.2.10` (admin, PowerShell shell). The box has no git: scripts are copied with scp.
- Working directory on the box: `C:\local-llm\` (`bin, downloads, models, config, logs, scripts, tmp, state`). Everything this project installs or stores lives there.
- Power: sleep, hibernate and hybrid sleep off (AC timeouts 0, hibernation not enabled); Wi-Fi adapter may not be powered off to save power. `scripts\host\prepare.ps1` re-checks and corrects toward "off"; rerun it after any Windows or driver update.

## Endpoint

| | |
|---|---|
| URL | `http://192.0.2.10:8080/v1` (chat: `/v1/chat/completions`, health: `/health`) |
| Model id | `qwen4-35b-a3b` (unsloth/Qwen4-35B-A3B-GGUF `UD-IQ4_NL`, HF commit `85a5118`) |
| Server | llama.cpp `llama-server` b13024, Windows CUDA 12.4 build + cudart (`C:\local-llm\bin\llama-b13024\`) |
| Profile | ctx 32768, 1 slot, thinking off, `-ngl 999 --n-cpu-moe 31` (layers whose experts stay in RAM, of 40), `-fa on`, MTP speculative decoding (`--spec-type draft-mtp --spec-draft-n-max 2`), engram table in RAM, no mmap |
| Firewall | inbound allow `local-llm TCP 8080`: local 192.0.2.10, remote 192.0.2.0/24 only |
| Auth | none: the LAN subnet is the trust boundary |

Measured S1 numbers: see `docs/DECISIONS.md` (2026-12-06 entry).

## Commands

From devpc (repo root), copy scripts to the box:

```
scp -r scripts/host scripts/serving scripts/network scripts/voice scripts/service scripts/health user@192.0.2.10:C:/local-llm/scripts/
```


**Regroup deploy (S4, `scripts/{stt,tts,voices,livekit}` moved to `scripts/voice/`).** The box still has the old `C:\local-llm\scripts\{stt,tts,voices,livekit}` (left untouched = rollback). Order: (1) `scp -r scripts/voice scripts/service scripts/benchmark ...:C:/local-llm/scripts/` (new tree beside the old one); (2) on the box `scripts\service\install.ps1 -DryRun` (a real re-register is NOT needed: the WinSW XMLs only name `scripts\service\run.ps1`, which now points at `scripts\voice\{stt,tts}\start.ps1`; services pick it up at their next restart/boot. Done 2026-12-06: copied, dry-run OK, no restart); (3) check `scripts\health\check.ps1`; (4) once happy, delete the old `scripts\{stt,tts,voices,livekit}` dirs on the box. Rollback: re-run the old `service\install.ps1` from the previous commit.
On the box (`ssh ...` then), each script takes `-DryRun` and ends `OK` / `FAILED (exit N)`; logs in `C:\local-llm\logs\`:

```
powershell -NoProfile -ExecutionPolicy Bypass -File C:\local-llm\scripts\host\prepare.ps1
powershell -NoProfile -ExecutionPolicy Bypass -File C:\local-llm\scripts\serving\install.ps1            # -Quant UD-IQ3_XXS for the fallback
powershell -NoProfile -ExecutionPolicy Bypass -File C:\local-llm\scripts\network\lan-rule.ps1 -Name "local-llm TCP 8080" -Port 8080 -LocalAddress 192.0.2.10 -Program "*llama-server*"
powershell -NoProfile -ExecutionPolicy Bypass -File C:\local-llm\scripts\serving\start.ps1 -Background -ListenAddress "0.0.0.0"
```

`start.ps1` without `-Background` runs the server in the current console (Ctrl+C stops it).
`-Background` launches it hidden through WMI so it outlives the SSH session, then waits for `/health`.

Since S3 the LLM, STT and TTS run as boot services (see "Boot services" below); the manual
`start.ps1` launches are for debugging with the services stopped.

Quick test from devpc:

```
curl -N http://192.0.2.10:8080/v1/chat/completions -H "Content-Type: application/json" \
  -d '{"model":"qwen4-35b-a3b","stream":true,"messages":[{"role":"user","content":"Say hello in five words."}]}'
```

## Locations outside C:\local-llm

`start.ps1` points TEMP/TMP, `CUDA_CACHE_PATH`, `LLAMA_CACHE` and `HF_HOME` into `C:\local-llm\`
and starts the server with working directory `C:\local-llm`. Windows-managed state that stays
outside the root: the firewall rule (Windows Firewall store), the power-plan values and the Wi-Fi
adapter's power setting (registry/WMI), and the NVIDIA driver itself (not installed or changed by
this project). CUDA sysmem fallback is left at the driver default; llama.cpp places tensors explicitly
(`--fit off`, `--n-cpu-moe`), so it is not relied on.

## Coding endpoint (S1d, 2026-12-06)

The same llama-server on 8080 serves coding clients alongside voice (STT + TTS stay resident).

### Client recipe

| Setting | Value |
|---|---|
| Base URL (OpenAI-compatible) | `http://192.0.2.10:8080/v1` (tailnet: `http://192.0.2.30:8080/v1`) |
| API key | none; clients that insist on one: any string (e.g. `sk-local`) |
| Model id | `qwen4-35b-a3b` |
| Context | 32768 tokens (prompt + output) for the one request being served |
| Sampling (server defaults, Qwen card non-thinking: verified 2026-12-06) | temperature 0.7, top_p 0.8, top_k 20, min_p 0, presence_penalty 1.5, repetition_penalty 1.0. Clients that send their own values override these; leave them unset or set exactly these. |
| Thinking | off by default. Per request: `"chat_template_kwargs": {"enable_thinking": true}` (card: thinking sampling temperature 1.0, top_p 0.95, top_k 20, presence_penalty 0) |
| Tool calling | OpenAI `tools` / `tool_calls` work as-is (llama-server's Jinja chat template is on by default in b13024; no extra flag) |
| Queue | 1 slot: a second request waits until the first finishes (it is not rejected) |

Clients that work through an OpenAI-compatible base URL: **Continue** (VS Code / JetBrains: provider `openai`, `apiBase` above, model above), **Aider** (`aider --openai-api-base http://192.0.2.10:8080/v1 --openai-api-key sk-local --model openai/qwen4-35b-a3b`), **opencode** (custom provider with `@ai-sdk/openai-compatible`, `baseURL` above), and any OpenAI SDK. **Claude Code is not a supported client:** llama-server does answer the Anthropic `/v1/messages` shape (checked with one request), but Claude Code's own system prompt and tool list take a large share of the 32k context and it was not tested; use it with Claude.

```
curl -N http://192.0.2.10:8080/v1/chat/completions -H "Content-Type: application/json" -d '{
  "model": "qwen4-35b-a3b", "stream": true, "max_tokens": 800,
  "temperature": 0.7, "top_p": 0.8, "top_k": 20, "presence_penalty": 1.5,
  "messages": [{"role": "user", "content": "Write a PowerShell function that retries a web request 3 times with backoff."}]}'
```

### Tuning sweep (2026-12-06)

`scripts\benchmark\llm-sweep.ps1` on the box (copy with `scp ... scripts/benchmark/llm-sweep.ps1 ...:C:/local-llm/scripts/benchmark/`; run `llm-sweep.ps1 -StopService -Settings 31/32768/0/1,30/16384/0/1`, settings = n-cpu-moe/ctx/moe-cache MiB/slots; it stops `local-llm-llm`, runs each setting on 127.0.0.1:8090 for ~70 s, and always starts the service again; the LLM is down for the whole sweep, voice is not). Prompt: `service/install.ps1` + `livekit/install.ps1` + an edit request = 6981 tokens, `cache_prompt` off, max_tokens 600 (all 600 generated), MTP on, 3 runs each; STT + TTS resident. VRAM: llama-server dedicated (Windows GPU counter); card = nvidia-smi total with all services.

| `--n-cpu-moe` | ctx | moe-cache MiB | LLM VRAM MiB | card MiB | prompt tok/s (median) | gen tok/s (3 runs) | median |
|---|---|---|---|---|---|---|---|
| 30 | 8192 | 0 | 8577 | 13362 | 878 | 60.8, 61.8, 61.6 | 61.6 |
| 30 | 16384 | 0 | 8799 | 13582 | 881 | 62.3, 62.6, 61.2 | 62.3 |
| 30 | 32768 | 0 | 9363 | 14142 | 878 | 61.7, 61.1, 62.3 | 61.7 |
| 30 | 16384 | 512 | 9311 | 14098 | 842 | 49.7, 49.2, 50.1 | 49.7 |
| **31** | **32768** | 0 | **8900** | **13678** | 853 | 59.6, 59.9, 60.4 | **59.9** |
| 33 | 32768 | 0 | 7973 | 12750 | 806 | 55.6, 57.5, 57.7 | 57.5 |
| 28 | 16384 | 0 | 9725 | 14510 | 935 | 64.6, 64.7, 63.3 | 64.6 |
| 26 | 16384 | 0 | 10651 | 15440 | 995 | 68.2, 67.3, 68.0 | 68.0 |

- **Chosen: `--n-cpu-moe 31`, ctx 32768** (8.9 GB, inside the ~9 GB LLM budget; card 13.7 GB of 16, under the 15 GB cap). Context is cheap on this hybrid model: 8k -> 16k costs 222 MiB, 16k -> 32k 564 MiB. One expert layer moved to the GPU costs ~463 MiB and gains ~1-2 tok/s; N=30 at 32k is 3% faster but 150 MiB over the LLM budget.
- **`--moe-cache-mib` 512 made decode ~20% slower** (49.7 vs 62.3) and costs VRAM: off.
- **`--parallel 2`** (32k shared, `--kv-unified`, N=31, 4270-token prompt): +100 MiB (9000 MiB). One request alone 55.4 tok/s; two at once 34.6 + 34.0 tok/s (aggregate 68.6, +24%) and prompt processing halves per request. Kept at **1 slot**: each coding job finishes faster, and a second concurrent generation would add more GPU contention for voice.
- **Thinking off vs on** (`scripts/benchmark/coding-probe.mjs --mode think`, a PowerShell StrictMode question, max_tokens 4000): off answered correctly in 5.6 s (256 tokens); on spent all 4000 tokens reasoning (80 s) and returned no answer. Thinking off stays the default; turn it on per request only with a large max_tokens budget.
- **Tool calling** (`coding-probe.mjs --mode tools`): the model returned `finish_reason: tool_calls` with `get_file {"path":"serving/start.ps1"}`, and after the tool result answered correctly (port 8080, `--reasoning off`). No `--jinja` flag needed (default on).

### Voice during coding, re-run with the S1d profile (2026-12-06)

Deployed (`local-llm-llm` restarted 05:20:15 -> healthy 05:20:25 CT, 10 s) and re-ran `scripts\benchmark\run.ps1` (3 runs, same clip/sentence/prompt as S2). Results: devpc `.tmp\benchmark\20261206-052215\`.

| Metric | S2 (N=30, 8k) | S1d (N=31, 32k) |
|---|---|---|
| GPU memory, all three warm | 13138 MiB | 13708 MiB |
| TTS first audio during generation, median (max) | 505 (698) ms | 401 (415) ms |
| STT final after END_OF_AUDIO during generation, median (max) | 0.444 (0.457) s | 0.311 (0.376) s |
| LLM gen tok/s alone, median | 55.0 | 50.3 |
| LLM gen tok/s with voice, median | 48.6 | 45.2 |

Voice is no worse (both medians better; the spread is Wi-Fi and keep-warm timing, so read them as "same"). LLM decode in this test is ~7% lower than S2: about 3% is N=31 (sweep above), the rest is run-to-run MTP acceptance on this short prompt (S2 alone ranged 49-56). The sweep's 6981-token prompt is the better speed reference.

## Speech-to-text (STT, port 8081)

- URL: `http://192.0.2.10:8081` (LAN only: firewall rule "local-llm STT TCP 8081", `scripts/network/lan-rule.ps1`).
  - `ws://192.0.2.10:8081/`: WhisperLive protocol. First a JSON text frame (may be `{}`; defaults `use_vad=true`, `language=en`, `same_output_threshold=3`), then binary 16 kHz mono PCM s16le frames; `b"END_OF_AUDIO"` flushes the final. Replies `{"segments":[{start,end,text,completed}]}`: `completed=false` = revisable partial, `true` = final.
  - `POST /v1/audio/transcriptions`: OpenAI-compatible, multipart `file` = 16 kHz mono WAV. The `model` field is ignored (one resident model).
  - `GET /health`: 200 when the model is loaded, 503 while loading.
- Stack: WhisperLive 0.11.0 + faster-whisper 1.2.0 (CTranslate2 4.9.2, CUDA float16), model `large-v3-turbo`; one model shared by websocket and REST. `scripts/voice/stt/server.py` only bridges the two upstream servers onto one port.
- Files: everything under `C:\local-llm\stt\` (CPython 3.12 in `python\`, `venv\`, models in `models\<name>\`, caches in `cache\`/`hf\`, `tmp\`, logs in `stt\logs\`).
- Install: `scripts\voice\stt\install.ps1 [-DryRun]` (models small, distil-large-v3, large-v3-turbo). Firewall: `scripts\network\lan-rule.ps1 -Name "local-llm STT TCP 8081" -Port 8081 -LocalAddress 192.0.2.10 -Program "*python*" [-DryRun]`.
- Start: `scripts\voice\stt\start.ps1` (foreground) or `-Background` (hidden, survives SSH, waits for /health). Stop: `scripts\voice\stt\start.ps1 -Stop`. Other model: `-Model small`.
- Probe from devpc (Node 22 + ffmpeg): `node scripts/voice/stt/probe.mjs --audio <input file> --start <s> --dur <s> --flush`.
- Measured 2026-12-06 (turbo, LLM not running): STT VRAM ~1.95 GB (nvidia-smi total 479 -> 2430 MiB); first partial ~1.2 s after audio starts; final after END_OF_AUDIO median ~0.24 s (0.15-0.97); final from silence alone median ~1.0 s (0.53-3.5); REST real-time factor 0.023 on 58 s, ~0.6 s wall for 5-7 s clips.
- Outside the root (Windows-managed): the firewall rule; registry key `HKCU\Software\Python\Astral\CPython3.12.16` written by the first `uv python install` (later runs pass `--no-registry`).

## Text-to-speech (TTS, port 8082)

- URL: `http://192.0.2.10:8082` (LAN only: firewall rule "local-llm TTS TCP 8082", `scripts/network/lan-rule.ps1`; tailnet via the existing "local-llm tailnet" rule).
  - `POST /v1/audio/speech` `{"model": any, "input": text, "voice": "skippy", "response_format": "pcm"}`: chunked raw PCM s16le mono; the rate is in the `X-Sample-Rate` response header (24000 for both engines, no resampling). A client disconnect stops synthesis. Only `pcm` is accepted.
  - `GET /health`: 200 `{engine, voices, sample_rate}` when loaded and warmed up, 503 while loading.
- Engines (one resident at a time, `-Engine`): **xtts** = XTTS-v2 via coqui-tts 0.28.0 (default, running); **f5** = F5-TTS v1 Base 1.2.0 (challenger). `scripts/voice/tts/server.py` only loads the engine, prepares voices and streams; synthesis is the upstream streaming code (`engines/<name>.py`).
- Licenses (personal use only, both non-commercial): XTTS-v2 weights = Coqui Public Model License 1.0.0 (non-commercial; code MPL-2.0); F5-TTS v1 Base weights = CC-BY-NC-4.0 (code MIT), Vocos vocoder MIT.
- Voices: `C:\local-llm\voices\<id>\ref.wav` (mono clip, 6-20 s of one speaker) + `ref.txt` (its exact transcript; F5 needs it). `voice` in the request = the folder name. Restart the service after changing a clip. Audio is never committed.
- Files: everything under `C:\local-llm\tts\` (CPython 3.12 in `python\`, one venv per engine `venv-xtts\` / `venv-f5\`, models in `models\{XTTS-v2,F5-TTS,vocos-mel-24khz}\`, caches in `cache\`/`hf\`, `tmp\`, logs in `logs\`, sample WAVs in `samples\`).
- Install: `scripts\voice\tts\install.ps1 [-Engine xtts,f5] [-DryRun]`. Firewall: `scripts\network\lan-rule.ps1 -Name "local-llm TTS TCP 8082" -Port 8082 -LocalAddress 192.0.2.10 -Program "*python*" [-DryRun]`.
- Start: `scripts\voice\tts\start.ps1 [-Engine xtts|f5]` (foreground) or `-Background` (hidden, survives SSH, waits for /health). Stop: `scripts\voice\tts\start.ps1 -Stop`.
- Probe from devpc (Node 22 + ffmpeg): `node scripts/voice/tts/probe.mjs --out .tmp/tts-probe --stt http://192.0.2.10:8081 [--runs 3] [--cancel-after-first]` (first-chunk latency, WAVs, STT round-trip word error rate).
- Measured 2026-12-06 from devpc (Wi-Fi box, STT warm, LLM not running), temporary 12 s Skippy voice reference, 3 sentences (18/77/174 chars) x 3 runs:

  | Engine | First PCM chunk, warm | First request after idle (>= ~20 s) | Real-time factor (long) | STT round-trip WER | VRAM (total, STT ~2.4 GB incl. desktop) | Launch -> /health 200 |
  |---|---|---|---|---|---|---|
  | XTTS-v2 | median 183 ms (169-214) | 243-557 ms | 0.18 | 0 / 9 | 4.65 GB loaded, 5.56 GB peak after synthesis (~3.1 GB) | 12-18 s |
  | F5-TTS (NFE 32) | median 996 ms (963-1214) | - | 0.25 | 0 / 9 | 3.6 GB (~1.2 GB) | ~30 s |

  Clone check (cosine similarity of XTTS speaker embeddings vs the reference; 58 built-in non-clone XTTS voices score max 0.525, median 0.181): XTTS outputs 0.76-0.77, F5 outputs 0.83-0.88 for sentences >= 4 s (both ~0.49 for the 1 s sentence, too short to score). The voice-quality verdict is the owner's blinded A/B.
- Outside the root (Windows-managed): the firewall rule; GPU shader cache `%LOCALAPPDATA%\D3DSCache` (driver). `uv python install` runs with `--no-registry`.

### Skippy reference pick (S2, 2026-12-06)

`scripts/voice/voices/pick-ref.ps1` (devpc, `-DryRun`) installs each candidate as `voices\skippy\ref.wav`, restarts the TTS service, runs `probe.mjs` (3 sentences x 3 runs, STT round trip), then scores on the box with `score_refs.py`: **similarity = cosine of XTTS-v2 speaker-encoder embeddings (same method as S1c), each output (>= 3 s) vs the mean over the 26-clip comparison set minus the candidate's own clip**. Clip checks: STT transcript vs manifest (all 0 WER), set consistency, pause floor (5th-percentile 20 ms level, <= -40 dBFS). Rank: similarity (0.01 bands), 10-20 s first, WER, first audio.

| Rank | Clip | s | Output sim | Output WER | First audio median / max ms | Clip set sim | Pause floor dB |
|---|---|---|---|---|---|---|---|
| 1 | **temp** (S1c clip, kept) | 12.2 | 0.715 | 0.008 | 179 / 223 | 0.842 | -54.8 |
| 2 | ft_003 | 14.0 | 0.696 | 0 | 178 / 244 | 0.840 | -80.0 |
| 3 | ft_009 | 14.1 | 0.700 | 0.015 | 178 / 257 | 0.837 | -84.6 |
| - | ref_20s / ref_10s / ft_013 / ft_020 / ref_06s | | 0.690 / 0.684 / 0.678 / 0.678 / 0.676 | | 167-184 median | | |
| excluded | ft_014 (set sim 0.708, > 0.1 below median 0.847) | 11.3 | 0.574 | | | | |

Winner = the existing temporary clip, so the installed reference is unchanged (a copy is kept as `ref-temp.wav/.txt`). Top-3 samples: `C:\local-llm\tts\samples\refpick\` and devpc `.tmp\tts-samples\refpick\` (README + results.json). The spread is small (0.68-0.72); the owner's A/B decides.

### TTS first audio after idle (S2, 2026-12-06)

Target (ElevenLabs parity): first audio < ~500 ms after any idle gap. `node scripts/voice/tts/probe.mjs --runs 3 --gaps 20,60,300` from devpc (Wi-Fi box, STT + LLM services up, idle), 77-char sentence; per cell the 3 runs (ms). "Server" = the TTS log line `first chunk N ms after request (N ms waiting for the GPU lock)`, i.e. compute only; client minus server = network.

| Config | Client gap 20 s | 60 s | 300 s | Client median / max | Server gap 20 s | 60 s | 300 s |
|---|---|---|---|---|---|---|---|
| Before: keep-warm every 15 s, first chunk only | 670, 324, 328 | 372, 479, 412 | 395, 382, 377 | 382 / 670 | 421, 297, 328 | 360, 469, 391 | 391, 344, 359 |
| Keep-warm every 5 s, full synthesis | 601, 323, 319 | 340, 177, 172 | 182, 271, 319 | 319 / 601 | 313, 281, 297 | 313 (156 waiting), 156, 172 | 157, 250, 312 |
| **Kept: keep-warm 5 s full + GPU clock floor 1500 MHz** | 570, 381, 418 | 180, 177, 180 | 216, 227, 231 | **227 / 570** | 219, 375, 391 | 171, 156, 156 | 203, 203, 203 |

- Compute after idle is now 156-391 ms (warm ~170). Every client sample over 500 ms was Wi-Fi: 570 = 219 server + ~350 network, 601 = 313 + ~290, 670 = 421 + ~250. The 20 s gap is the slowest cell in every config (cause not found).
- The idle cost is GPU clocks: the RTX 4080 drops to 210 MHz (P8) within ~1 s of idle, so even a 5 s keep-warm finds it cold. `nvidia-smi -lgc 1500,3165` keeps the floor at 1500 MHz (boost unchanged); idle draw ~25 W -> ~45-50 W.
- A keep-warm can hold the GPU lock when a real request arrives (seen once: 156 ms waiting).
- Persistence: keep-warm via `run.ps1` (`KeepWarmS = 5; KeepWarmFull`). The clock lock needs admin (LocalService gets "does not have permission") and resets on reboot, so `scripts\service\gpu-clock.ps1` (admin, `-DryRun`) applies it and registers the startup task `local-llm-gpu-clock` (SYSTEM, runs `nvidia-smi -lgc 1500,3165`). Undo: `gpu-clock.ps1 -Undo` (`nvidia-smi -rgc` + removes the task). No driver-global setting (power mode, NVIDIA "prefer maximum performance") was changed. Pre-S2 TTS scripts kept on the box as `scripts\voice\tts\*.pre-s2`.

### Combined benchmark: voice during coding (S2, 2026-12-06)

`scripts\benchmark\run.ps1` from devpc (3 runs each, all three services warm, keep-warm 5 s + clock floor on), STT clip `ref_06s` (5.87 s), TTS 77-char sentence, LLM = 600-token coding generation (`llm.mjs` on `run.ps1`). Results: devpc `.tmp\benchmark\20261206-044410\`.

| Metric | Voice idle | Voice during a 600-token LLM generation |
|---|---|---|
| TTS first audio, client ms | 206, 248, 252 (median 248) | 698, 505, 331 (median 505) |
| TTS first chunk, server ms (waiting for GPU lock) | 156, 218, 219 (0, 0, 63) | 671 (140), 469 (0), 297 (0) |
| STT final after END_OF_AUDIO s | 0.245, 0.414, 0.469 (median 0.414) | 0.457, 0.444, 0.325 (median 0.444) |
| STT REST wall s (5.87 s clip) | median 0.229 | median 0.330 |
| LLM generation tok/s | alone 49.2, 56.0, 55.0 (median 55.0) | with voice 49.9, 47.9, 48.6 (median 48.6, -12%) |

- GPU memory with all three warm: 13138 / 16376 MiB used (incl. desktop), ~3.2 GB free: the Amendment 3 budget holds.
- LLM prompt processing: 759 tok/s on a 1729-token cold prompt; later runs reuse the prompt cache (4 new tokens), so the overlap measured is generation only. Overlap held for TTS in all 3 runs; for STT in 2 of 3 (run 1's LLM finished first).
- Bars under load: **STT meets its bar** (final ~0.44 s, same as idle; idle spread is Wi-Fi). **TTS misses**: compute 297-671 ms vs ~200 idle; the network was only ~30 ms. A keep-warm that fired between runs added 140 ms of lock wait to the worst one.
- Queue vs yield (Amendment 3), recommendation only, gate not built: keep **queue** (coding on one slot, never preempted) as long as voice and coding rarely overlap, since the cost is ~+300 ms on TTS first audio only while a generation is running and -12% LLM tok/s. If Command Deck will run coding jobs during voice sessions, **yield is needed**, but the Amendment 3 request gate (coding waits while voice is busy) only stops NEW coding requests; a generation already running still contends. The gate would have to cancel the in-flight generation and resume it afterwards (the prompt cache makes the re-prompt cheap) to protect the TTS bar. Cheap first step either way: skip the TTS keep-warm while the LLM is generating (it only adds lock waits then; the GPU is already clocked up).

## Boot services (S3, 2026-12-06)

_Update 2026-12-09: five services now (stt, tts, llm, livekit, voice), all delayed-auto; a hands-off reboot brought all five up in 129 s and voice `/health` ok at 186 s. The box restarts daily at 6:00 AM CT (`scripts\service\daily-restart.ps1`, skipped while a voice session is active). See docs/GOTCHAS.md._

- Originally three Windows services (stt, tts, llm; livekit and voice were added later, see above), all **Automatic (delayed start)**, running as **NT AUTHORITY\LocalService** (no password; verified to run CUDA inference on the RTX 4080): `local-llm-stt` (8081), `local-llm-tts` (8082), `local-llm-llm` (8080). Nobody needs to log in. A fourth, `local-llm-livekit` (7880), was added in S1g (see "LiveKit server" below); `install.ps1 -Service <ids>` / `uninstall.ps1 -Service <ids>` act on a subset and leave the rest running.
- Wrapper: WinSW v2.12.0 (`WinSW-x64.exe`, SHA-256 `05b82d46...b3a0da`, kept in `C:\local-llm\downloads\winsw\`), copied per service to `C:\local-llm\bin\winsw\local-llm-<svc>.exe` with its generated `.xml`.
- Each service runs `scripts\service\run.ps1 -Service <svc>`: trims old per-launch logs (newest 10 kept), waits for the previous service's `/health` (boot load order STT -> TTS -> LLM, so the models load one at a time), stops any stale instance, then runs the area's `start.ps1` in the foreground with the same flags as the old manual launch.
- Recovery: restart 10 s after a failure, at most 3 times per hour (then it stays stopped until the next hour or a manual start). Tested: killing the STT interpreter brought it back healthy in 13 s.
- TTS keep-warm: after 5 s without a request the TTS service synthesises "Okay." in full (discarded; it stops after the current chunk if a real request is waiting) (`server.py --keep-warm-s/--keep-warm-full`, 0 = off), plus the GPU clock floor from `gpu-clock.ps1`; results in "TTS first audio after idle" above.
- Reboot test 2026-12-06 (nobody logged in, no auto-logon): boot 03:14:19 CT, services start 03:16:30 (delayed start ~2 min), STT healthy 03:16:37, TTS 03:17:03, LLM 03:17:17, i.e. all three answer ~3 min after power-on. (2026-12-09 reboot with all five services: voice `/health` ok 186 s after boot.)
- Logs: wrapper stdout/stderr `C:\local-llm\logs\service\local-llm-<svc>.{out,err,wrapper}.log` (rolled at 10 MB, 5 kept); per-launch logs as before (`logs\llama-server-*.log`, `logs\serving-start-*.log`, `stt\logs\`, `tts\logs\`, newest 10 kept).
- Commands (on the box, from any directory; each takes `-DryRun` and ends `OK` / `FAILED (exit N)`). Copy scripts first: `scp -r scripts/service scripts/health user@192.0.2.10:C:/local-llm/scripts/`.

```
powershell -NoProfile -ExecutionPolicy Bypass -File C:\local-llm\scripts\service\install.ps1        # stops manual instances, (re)registers, starts, waits for health
powershell -NoProfile -ExecutionPolicy Bypass -File C:\local-llm\scripts\service\uninstall.ps1      # rollback: stop + delete the services
powershell -NoProfile -ExecutionPolicy Bypass -File C:\local-llm\scripts\service\uninstall.ps1 -StartManual   # rollback to the pre-S3 hidden manual launch
Restart-Service local-llm-tts      # e.g. after changing a voice clip; Stop-Service / Start-Service likewise
```

- Health (from devpc or the box): `powershell -NoProfile -ExecutionPolicy Bypass -File scripts\health\check.ps1 [-SttWav <16 kHz mono wav>] [-HostName 127.0.0.1 -Local]`. Checks `/health` on all three, LiveKit `GET :7880/` = `OK`, plus one real LLM completion, STT transcription (skipped with a note when no WAV is found; default = newest `.tmp\**\*.16k.wav`) and TTS synthesis; `-Local` adds service state/account (all four services), GPU memory per process, power settings and that each server's executable and working directory are under `C:\local-llm\`.
- Outside the root (Windows-managed): the service entries (`HKLM\SYSTEM\CurrentControlSet\Services\local-llm-*`) and their Service Control Manager events in the System event log. LocalService's profile (`C:\Windows\ServiceProfiles\LocalService`) gets only PowerShell's own `ModuleAnalysisCache` / `StartupProfileData` (checked 2026-12-06); the servers write nothing there, every temp/cache path is set inside the root by `start.ps1`.

## Network pin and Tailscale (S1f, 2026-12-06)

- **Wi-Fi MAC `00:00:00:00:00:02`** is the address to reserve at 192.0.2.10 in the UniFi main router
  (fixed-IP DHCP reservation, name "gpubox"; Windows stays on DHCP). The Ethernet NIC
  (`00:00:00:00:00:01`) is disconnected with no IP, so it is not reserved. Reservation DONE 2026-12-06 (UniFi fixed IP, network Default, read-back verified, no conflict). UniFi API notes: use curl.exe -k (PS 5.1 Invoke-RestMethod fails TLS); the hostname secret already includes https://. To pin the Ethernet NIC later, ask Skippy. Removal:
  remove it in UniFi (Client Devices > gpubox > Settings > Fixed IP Address off).
- **Tailscale** installed by `scripts/network/tailscale.ps1` (run on the box, `-DryRun` first): signed MSI
  from pkgs.tailscale.com, kept in `C:\local-llm\downloads\tailscale\`; the install itself lands in
  `C:\Program Files\Tailscale\` (unavoidable). The service starts automatically at boot; node name
  `gpubox`; `tailscale up --unattended` ran in the background (output `C:\local-llm\logs\tailscale-up.log`,
  login approved by the owner 2026-12-06; tailnet IP 192.0.2.30, direct 16 ms from devpc). No exit node, no subnet routing. winget's source was
  broken on this box (0x8a15000f), hence the direct MSI.
- **Firewall:** one extra rule, `local-llm tailnet`: inbound TCP 8080, 8081, 8082 from `100.64.0.0/10`
  (all profiles). The LAN rules `local-llm TCP <port>` are unchanged.
- **Rollback:** `tailscale logout` (then uninstall "Tailscale" in Apps, or `msiexec /x` the MSI);
  `Remove-NetFirewallRule -DisplayName 'local-llm tailnet'`; delete the node in the Tailscale admin console.

## LiveKit server (S1g, 2026-12-06)

- **What:** native Windows `livekit-server` **1.13.11** (`livekit_1.13.11_windows_amd64.zip`, SHA-256 `5d071ea43339f0140d24a66f0b2ff8a7bf6c4d0dceb19b30abca835670213667`, kept in `C:\local-llm\downloads\livekit\`), exe at `C:\local-llm\bin\livekit\livekit-server.exe`, run by the boot service **`local-llm-livekit`** (WinSW, LocalService, delayed auto start, restart 10 s after a failure up to 3/hour). No GPU; no load order (starts alongside the others). For Command Deck's local voice stack.
- **Ports** (all inbound-allowed from `192.0.2.0/24` and `100.64.0.0/10`, any local address, rules `local-llm livekit TCP` and `local-llm livekit UDP`): TCP **7880** signalling + API (`ws://192.0.2.10:7880`, `GET /` answers `OK`), TCP **7881** ICE over TCP, UDP **50000-50100** ICE/media.
- **Config:** `C:\local-llm\livekit\livekit.yaml` (no secret; aligned with Command Deck's `src/voice-service/deploy/livekit.yaml`): `use_external_ip: false`, `node_ip: 192.0.2.10`, `room.auto_create: true`, `empty_timeout: 60`, log level info. Logs: `C:\local-llm\livekit\logs\local-llm-livekit.{out,err,wrapper}.log` (rolled at 10 MB, 5 kept).
- **Secrets:** `C:\local-llm\config\secrets\livekit.env` only (never in git, never on devpc). Folder ACL: SYSTEM + Administrators full, LocalService read, inheritance removed (no Authenticated Users). Lines: `LIVEKIT_API_KEY=` (key name `gpubox`), `LIVEKIT_API_SECRET=` (32 random bytes, hex), `LIVEKIT_KEYS=` (`<key>: <secret>`, what livekit-server reads). `run.ps1 -Service livekit` sets `LIVEKIT_KEYS` in the server's environment from this file; `install.ps1` generates the file only when it is missing (rerunning keeps the pair).
- **How Command Deck reads the pair:** over ssh as admin, into its process environment, never to disk on devpc, e.g. `ssh user@192.0.2.10 "Get-Content C:\local-llm\config\secrets\livekit.env"` and take `LIVEKIT_API_KEY` / `LIVEKIT_API_SECRET`. CD's own `scripts\voice\local\check-livekit.ps1 -Apply` needs the file on disk, so run it on the box (it passed 3/3 there on 2026-12-06).
- **Install / rollback** (on the box, any directory, `-DryRun` first; copy `scripts/voice`, `scripts/service`, `scripts/network`, `scripts/host`, `scripts/health` to `C:\local-llm\scripts\` first):

```
powershell -NoProfile -ExecutionPolicy Bypass -File C:\local-llm\scripts\voice\livekit\install.ps1          # binary, secrets, yaml, firewall, service (others untouched)
powershell -NoProfile -ExecutionPolicy Bypass -File C:\local-llm\scripts\service\uninstall.ps1 -Service livekit   # rollback: stop + delete the service
powershell -NoProfile -ExecutionPolicy Bypass -File C:\local-llm\scripts\network\lan-rule.ps1 -Name "local-llm livekit TCP" -Port 7880,7881 -Tailnet -Remove   # rollback: delete the two firewall rules
powershell -NoProfile -ExecutionPolicy Bypass -File C:\local-llm\scripts\network\lan-rule.ps1 -Name "local-llm livekit UDP" -Protocol UDP -Port 50000-50100 -Tailnet -Remove
```
  Then delete `C:\local-llm\bin\livekit`, `C:\local-llm\livekit` and `config\secrets\livekit.env` if wanted.
- **Verified 2026-12-06 from devpc:** `GET /` 200 `OK` on LAN and tailnet; `lk` 2.20.2 minted a token and `lk room join` connected (join response 15 ms); server ICE candidates `192.0.2.10` UDP 500xx + TCP 7881; ICE connected `192.0.2.20 <-> 192.0.2.10:50073` (UDP). Raw `/rtc` upgrade: 101 with a valid token, 401 with a tampered one.
- **Tailnet:** signalling works at `ws://192.0.2.30:7880`. Because `node_ip` replaces the IPv4 host candidates, the tailnet IPv4 (192.0.2.30) is never offered; media still connected from devpc via Tailscale's IPv6 (`fd7a:115c:a1e0::/48`) host candidates, which the `Tailscale-In` rule admits. A remote client without tailnet IPv6 would need `rtc.node_ip`/`advertise_internal_ip`/`ips` changes; not solved.

## voice-service host (S1h, 2026-12-06)

gpubox is prepared to host Command Deck's voice-service as the WinSW service **`local-llm-voice`** (TCP **4390**). **Command Deck deploys the code**, with its own script; nothing from CD is in this repo and the service is **Stopped / Manual** until the first deploy.

- **Contract (what CD can rely on):**
  - Deploy root `C:\local-llm\voice-service\` (CD copies code there and builds `venv\`); `cache\` and `logs\` exist, LocalService modify. WinSW logs: `voice-service\logs\local-llm-voice.{out,err,wrapper}.log` (10 MB x 5).
  - Command run by the service (via `scripts\service\run.ps1 -Service voice`, LocalService): `C:\local-llm\voice-service\venv\Scripts\python.exe -m voice_service.main serve`, working dir `C:\local-llm\voice-service`, env `VOICE_ENV_FILES=C:\local-llm\voice-service\voice.env;C:\local-llm\config\secrets\voice.env;C:\local-llm\config\secrets\livekit.env` (CD owns `voice-service\voice.env`, non-secret settings). Missing venv python: the run exits 1 with "voice-service is not deployed".
  - Secret: `C:\local-llm\config\secrets\voice.env` holds `VOICE_LOCAL_SERVICE_SECRET=<32 random bytes, hex>`, created once, never regenerated, never in git or on devpc; same ACL as `livekit.env` (SYSTEM + Administrators full, LocalService read, no inheritance). CD reads it over ssh as admin when it needs the value. `livekit.env` supplies `LIVEKIT_API_KEY` / `LIVEKIT_API_SECRET` / `LIVEKIT_KEYS`.
  - Python tooling: pinned **uv 0.13.13** at `C:\local-llm\bin\uv\uv.exe` (installed by `scripts\host\install-uv.ps1`, the one place the version/URL/SHA-256 live; the stt, tts and voice installers call it). Keep every cache inside `C:\local-llm` when building the venv, e.g. `UV_CACHE_DIR=C:\local-llm\voice-service\cache\uv`, `UV_PYTHON_INSTALL_DIR=C:\local-llm\voice-service\python`, `UV_PYTHON_PREFERENCE=only-managed`, `UV_NO_CONFIG=1`, `TEMP/TMP` under `voice-service\cache`.
  - Start / restart: `Restart-Service local-llm-voice` (admin; works from Stopped). Health: `GET http://192.0.2.10:4390/health` = 200 `{"status":"ok",...}`.
  - Firewall `local-llm voice`: TCP 4390 from `192.0.2.0/24` and `100.64.0.0/10` (an unrelated enabled rule `ms-resource:AppTitle` already covers ports 4381-4390; it is left alone).
- **After the first successful deploy** (on the box): `powershell -NoProfile -ExecutionPolicy Bypass -File C:\local-llm\scripts\service\install.ps1 -Service voice -Finalize` switches it to Automatic (delayed) with restart 10 s, 3 per hour, in place (the running service is not touched). Re-running `install.ps1 -Service voice` without `-Finalize` re-registers it Stopped / Manual again.
- **Health:** `scripts\health\check.ps1` reports the voice check `SKIP` (not a failure) while undeployed (`-Local`: service not Running; remote: nothing answering), `PASS` on 200 `{"status":"ok"}`, `FAIL` when the service is Running (or answers) and is not healthy.
- **Install / rollback** (on the box, any directory; copy `scripts\service`, `scripts\network`, `scripts\health` to `C:\local-llm\scripts\` first; `-DryRun` first):
```
powershell -NoProfile -ExecutionPolicy Bypass -File C:\local-llm\scripts\service\voice-install.ps1   # uv, secret, dirs, firewall, service (Stopped/Manual); others untouched
powershell -NoProfile -ExecutionPolicy Bypass -File C:\local-llm\scripts\service\uninstall.ps1 -Service voice   # rollback: stop + delete the service
powershell -NoProfile -ExecutionPolicy Bypass -File C:\local-llm\scripts\network\lan-rule.ps1 -Name "local-llm voice" -Port 4390 -Tailnet -Remove   # rollback: delete the firewall rule
```
  Then delete `C:\local-llm\voice-service`, `C:\local-llm\bin\uv` and `config\secrets\voice.env` if wanted (CD's rollback of a bad deploy is its own: put the previous code back and `Restart-Service local-llm-voice`).
- **Verified 2026-12-06:** `Get-Service local-llm-voice` Stopped / Manual (LocalService); `uv --version` 0.13.13; `voice.env` ACL read back as above; firewall rule read back; `check.ps1 -Local` passes for stt/tts/llm/livekit with the voice checks SKIPPED.

## Fine-tuning tooling (S1e, 2026-12-06)

Installed and smoke-tested only; no real training has been run. Everything is under `C:\local-llm\train\`: one venv per tool, managed CPython 3.12.16 in `train\python` (uv `--no-registry`), and every cache (uv, pip, HF_HOME, TEMP, XDG, Triton, Inductor, Unsloth's `unsloth_compiled_cache`) inside `train\`. Native Windows (the box has no WSL). Base models are copies in `train\models\` (the live TTS's `tts\models\` is only read).

| Tool | venv | Versions |
|---|---|---|
| Unsloth QLoRA | `train\unsloth\venv` | unsloth 2026.12.3, unsloth-zoo 2026.12.2, torch 2.8.0+cu126, triton-windows 3.4.0.post21, bitsandbytes 0.50.2, transformers 5.17.0, trl 1.15.0, peft 0.22.0, xformers 0.0.32.post2 |
| XTTS-v2 GPT fine-tune | `train\xtts-ft\venv` | coqui-tts 0.28.0 (its `TTS.demos.xtts_ft_demo` recipe) + coqui-tts-trainer 0.4.0, torch 2.8.0+cu126, transformers 5.20.2 |
| F5-TTS fine-tune | `train\f5-ft\venv` | F5-TTS 1.2.0 release source (`train\src\F5-TTS-1.2.0`, zip SHA-256 `45d4d358...a2b4`), editable; torch 2.8.0+cu126 |

**Install** (copy `scripts\train` to `C:\local-llm\scripts\train\` first; `-DryRun` first; logs in `train\logs\`):
```
powershell -NoProfile -ExecutionPolicy Bypass -File C:\local-llm\scripts\train\install-unsloth.ps1          # -Smoke: 1-step QLoRA
powershell -NoProfile -ExecutionPolicy Bypass -File C:\local-llm\scripts\train\install-tts-ft.ps1           # -Engine xtts|f5, -Smoke: few-step runs on 4 clips
```
**Dataset** (from devpc, any directory; needs `scripts\voice\voices\prepare-clips.ps1`'s `.tmp\voices`): `powershell -File scripts\train\prepare-dataset.ps1` builds `.tmp\train-data\skippy` and replaces `C:\local-llm\train\data\skippy` on the box: `wavs\` (24 kHz mono), `metadata.csv` (LJSpeech), `metadata_train.csv` / `metadata_eval.csv` (Coqui recipe), `metadata_f5.csv` (F5 `prepare_csv_wavs` input, absolute box paths), `dataset.json`. 2026-12-06 build: **95 clips, 18.1 min** (22 manifest ft clips + 73 new 2-15 s segments transcribed by the box STT), 92 train / 3 eval. STT-vs-manifest agreement on the 22 ft clips: WER 0.0 on all 22 (the manifest transcripts came from the same STT, so this shows the transcripts are reproducible, not that they are correct).

**Smoke results 2026-12-06** (GPU freed by stopping only `local-llm-llm`, twice: 05:34:26-05:35:52 and 05:36:58-05:37:45 CT):
- **Unsloth QLoRA:** 1 step on the 20-example MADE-UP toy set (tooling test only), Qwen3-1.7B bnb-4bit, LoRA r16: loss 7.212, peak VRAM 1.6 GiB reserved, ~2.3 s training, ~15 s total; adapter in `train\runs\smoke-llm\`. Re-run 05:40-05:41 CT: `install-unsloth.ps1 -Smoke` passed 3 of 3 times (once with `-X faulthandler`) with `local-llm-llm` still running (1.6 GiB fits in the ~2.7 GB left free). The two earlier access violations did not reproduce; see GOTCHAS.
- **F5-TTS:** `prepare_csv_wavs` + `finetune_cli` on 4 WAV files, 2 epochs = 8 updates, loss 0.58 -> 0.47, ~10 s training; peak VRAM not measured. **Leftover 6.7 GB smoke checkpoint:** `C:\local-llm\train\src\F5-TTS-1.2.0\ckpts\skippy_smoke\` (`model_last.pt` 5.4 GB + `pretrained_model_1250000.safetensors` 1.3 GB). Delete when the disk is needed: `Remove-Item -Recurse -Force C:\local-llm\train\src\F5-TTS-1.2.0\ckpts\skippy_smoke, C:\local-llm\train\src\F5-TTS-1.2.0\data\skippy_smoke_pinyin`.
- **XTTS-v2:** `install-tts-ft.ps1 -Engine xtts -Smoke` passed 05:43 CT (LLM stopped): 4 clips, 1 epoch, batch 2 = 2 optimizer steps, train step loss 4.234 (text CE 0.024, mel CE 4.210), eval loss 4.270, 41.5 s total (31 s of it first-batch loader time), **peak VRAM 10.36 GiB reserved**; it fit beside the running TTS and STT services in the ~11.7 GB the LLM stop frees. Output `train\runs\smoke-xtts\run\training\GPT_XTTS_FT-*\best_model_2.pth`. The first fixed run (05:41) trained fine but crashed printing the result JSON (`WindowsPath` not serialisable); fixed with `default=str`.

### First experiment

Pause the services first (admin PowerShell on the box) and restart them after; check with `scripts\health\check.ps1 -Local`:
- LLM QLoRA: `Stop-Service local-llm-llm` (frees ~9 GB). STT/TTS can stay up for a 1.7B-4B model.
- TTS fine-tune: `Stop-Service local-llm-llm, local-llm-tts` (and `local-llm-voice`, which needs the TTS). Start them again with `Start-Service local-llm-tts, local-llm-llm` (+ `local-llm-voice` if it was running).

Set the rooted environment in the shell first (the installers set the same): `$env:HF_HOME='C:\local-llm\train\hf'; $env:TEMP='C:\local-llm\train\tmp'; $env:TMP=$env:TEMP; $env:XDG_CACHE_HOME='C:\local-llm\train\cache\xdg'; $env:TRITON_CACHE_DIR='C:\local-llm\train\cache\triton'; cd C:\local-llm\train`.

1. **LLM QLoRA** (expected ~2 GB VRAM for Qwen3-1.7B 4-bit at 512 tokens; ~5-7 GB for a 4B at 2k): edit the toy `rows` in a copy of `smoke_llm.py` to load your JSONL, then
   `unsloth\venv\Scripts\python.exe -I C:\local-llm\scripts\train\smoke_llm.py --model unsloth/Qwen3-4B-unsloth-bnb-4bit --out runs\qlora-1 --steps 200`
2. **XTTS-v2** (expected ~8-10 GB VRAM at batch 2; the recipe's own default is 6 epochs, grad-accum 126):
   `xtts-ft\venv\Scripts\python.exe -I C:\local-llm\scripts\train\xtts_ft.py --data data\skippy --base models\XTTS-v2 --out runs\xtts-1 --epochs 6 --batch 2 --grad-accum 126`
   Output: `runs\xtts-1\run\training\GPT_XTTS_FT-*\best_model.pth` + the base `config.json`/`vocab.json`; to try it, point a copy of the TTS engine at that checkpoint (do not overwrite `tts\models\XTTS-v2`).
3. **F5-TTS** (expected ~10-14 GB VRAM full fine-tune at 3200 frames/batch; `--bnb_optimizer` cuts the Adam state):
   ```
   f5-ft\venv\Scripts\python.exe -m f5_tts.train.datasets.prepare_csv_wavs data\skippy\metadata_f5.csv src\F5-TTS-1.2.0\data\skippy_pinyin
   f5-ft\venv\Scripts\f5-tts_finetune-cli.exe --exp_name F5TTS_v1_Base --dataset_name skippy --finetune --pretrain models\F5TTS_v1_Base\model_1250000.safetensors --tokenizer pinyin --learning_rate 1e-5 --batch_size_per_gpu 3200 --batch_size_type frame --max_samples 64 --epochs 50 --num_warmup_updates 100 --save_per_updates 500 --last_per_updates 100 --keep_last_n_checkpoints 2 --logger tensorboard
   ```
   Checkpoints land in `src\F5-TTS-1.2.0\ckpts\skippy\` (`model_last.pt` is ~5.4 GB with optimizer state).

### S6: Skippy voice fine-tune experiment (tooling 2026-12-06, not yet run)

Plan: `docs/plans/2026-12-06-skippy-voice-finetune.md`. Copy `scripts\train`, `scripts\voice\tts`, `scripts\voice\voices` to `C:\local-llm\scripts\...` first. Run each step with `-DryRun` first. Logs in `train\logs\`.

1. **Transcript spot-check** (no listening; needs a Whisper model different from the STT service's, e.g. a large-v3 / medium.en CTranslate2 dir under `stt\models`; `--device cpu` if the GPU is short):
   `C:\local-llm\stt\venv\Scripts\python.exe -I C:\local-llm\scripts\train\check-transcripts.py --data C:\local-llm\train\data\skippy --model C:\local-llm\stt\models\<other-model> --threshold 0.15`
   Writes `mismatches.csv` + `transcript-check.csv` into the data dir (`--script <file>` adds the nearest line of a reference script). Fix the listed transcripts before the real run.
2. **One window: train** (stops `local-llm-llm` + `local-llm-tts` (+ `local-llm-voice`); the first call splits 8 clips into `data\skippy\heldout.txt`). Flow: train -> `finally`: start TTS, LLM, voice, wait for each `/health` (180 s), `check.ps1 -Local`. Prints the total downtime window.
   `powershell -NoProfile -ExecutionPolicy Bypass -File C:\local-llm\scripts\train\run-xtts-ft.ps1` (6 epochs; timing run: `-Epochs 2`)
   Launch it detached over ssh (WMI `Win32_Process.Create`), then read `train\logs\run-xtts-ft-<stamp>.log`: wall time per epoch, peak VRAM, per-service downtime, `run folder:`, final OK/FAILED. Time limits (any breach kills the trainer process tree, ends FAILED, services still restart and are waited for): `-TrainTimeoutMinutes` (default 3 x (Epochs x 50 s + 60 s), 18 min for 6 epochs), a watchdog (`-WatchdogMinutes 4`, first epoch +1: no new `[epoch-done]`), `-MaxMinutes 30` for train. The script prints "expected window ~N min, hard end HH:mm" first. Training runs its DataLoaders with 0 workers (workers respawned endlessly on Windows after epoch 2 on 2026-12-06). Retention also deletes failed runs (no `best_model*.pth` and no result JSON in their trainer log) and prunes every kept run to its best checkpoint.
   Retention after a successful run (`-KeepRuns 2`): the run keeps only its best checkpoint (other `checkpoint_*`/`best_model_*` .pth deleted; the copied base files stay) and only the newest 2 `train\runs\xtts-skippy-*` folders are kept; deleted paths and MiB freed are logged.
   `-GradAccum` defaults to 4 here (effective batch 8): the recipe's 126 gives under one optimizer step per epoch on ~90 clips. Unverified assumption; check the loss in the log.
3. **Manual test instance** (only to retry without retraining; stop `local-llm-llm` first, two TTS copies need ~11 GB): `start.ps1 -Port 8083 -Checkpoint <run folder or .pth> -Background`; stop only it: `Get-CimInstance Win32_Process -Filter "Name='python.exe'" | ? CommandLine -like '*--port 8083*' | % { Stop-Process -Id $_.ProcessId -Force }` (`start.ps1 -Stop` stops every TTS server).

Outside `C:\local-llm`: nothing new from S1e (checked the user profile for `.cache`, `.triton`, `AppData\Local\{uv,torch,triton,unsloth}`, `AppData\Roaming\uv`; the only hit, `AppData\Local\uv`, was last written 05:07 CT, before S1e started); Python registry entries are suppressed with `--no-registry`.

**Adopted fine-tune (S7).** `scripts\service\run.ps1 -Service tts` loads the fine-tune when `C:\local-llm\tts\models\skippy-ft\best_model.pth` exists (with `config.json` + `vocab.json` beside it), passing `-Checkpoint C:\local-llm\tts\models\skippy-ft -MaxSecPerChar 0.15`; otherwise it runs the zero-shot clone as before. It logs one `tts mode:` line saying which. The folder is a stable copy of the three files from `train\runs\xtts-skippy-20261206-070635\run\training\GPT_XTTS_FT-*` (outside run retention). The 0.15 cap must stay on live (runaway on short inputs). Voice reference `voices\skippy` is unchanged. Rollback: rename `tts\models\skippy-ft` and `Restart-Service local-llm-tts`.
