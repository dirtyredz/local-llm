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
| Profile | ctx 8192, 1 slot, thinking off, `-ngl 999 --n-cpu-moe N` (N = layers whose experts stay in RAM), `-fa on`, MTP speculative decoding (`--spec-type draft-mtp --spec-draft-n-max 2`), engram table in RAM, no mmap |
| Firewall | inbound allow `local-llm TCP 8080`: local 192.0.2.10, remote 192.0.2.0/24 only |
| Auth | none: the LAN subnet is the trust boundary |

Measured S1 numbers: see `docs/DECISIONS.md` (2026-12-06 entry).

## Commands

From devpc (repo root), copy scripts to the box:

```
scp -r scripts/host scripts/serving scripts/network user@192.0.2.10:C:/local-llm/scripts/
```

On the box (`ssh ...` then), each script takes `-DryRun` and ends `OK` / `FAILED (exit N)`; logs in `C:\local-llm\logs\`:

```
powershell -NoProfile -ExecutionPolicy Bypass -File C:\local-llm\scripts\host\prepare.ps1
powershell -NoProfile -ExecutionPolicy Bypass -File C:\local-llm\scripts\serving\install.ps1            # -Quant UD-IQ3_XXS for the fallback
powershell -NoProfile -ExecutionPolicy Bypass -File C:\local-llm\scripts\network\configure.ps1
powershell -NoProfile -ExecutionPolicy Bypass -File C:\local-llm\scripts\serving\start.ps1 -Background -ListenAddress "127.0.0.1,192.0.2.10"
```

`start.ps1` without `-Background` runs the server in the current console (Ctrl+C stops it).
`-Background` launches it hidden through WMI so it outlives the SSH session, then waits for `/health`.

**Stop the server:** `Get-Process llama-server | Stop-Process` (on the box, or
`ssh user@192.0.2.10 "Get-Process llama-server | Stop-Process"`).
It does not start at boot yet (S3).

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

## Speech-to-text (STT, port 8081)

- URL: `http://192.0.2.10:8081` (LAN only: firewall rule "local-llm STT TCP 8081", `scripts/network/stt-rule.ps1`).
  - `ws://192.0.2.10:8081/`: WhisperLive protocol. First a JSON text frame (may be `{}`; defaults `use_vad=true`, `language=en`, `same_output_threshold=3`), then binary 16 kHz mono PCM s16le frames; `b"END_OF_AUDIO"` flushes the final. Replies `{"segments":[{start,end,text,completed}]}`: `completed=false` = revisable partial, `true` = final.
  - `POST /v1/audio/transcriptions`: OpenAI-compatible, multipart `file` = 16 kHz mono WAV. The `model` field is ignored (one resident model).
  - `GET /health`: 200 when the model is loaded, 503 while loading.
- Stack: WhisperLive 0.11.0 + faster-whisper 1.2.0 (CTranslate2 4.9.2, CUDA float16), model `large-v3-turbo`; one model shared by websocket and REST. `scripts/stt/server.py` only bridges the two upstream servers onto one port.
- Files: everything under `C:\local-llm\stt\` (uv in `bin\`, CPython 3.12 in `python\`, `venv\`, models in `models\<name>\`, caches in `cache\`/`hf\`, `tmp\`, logs in `stt\logs\`).
- Install: `scripts\stt\install.ps1 [-DryRun]` (models small, distil-large-v3, large-v3-turbo). Firewall: `scripts\network\stt-rule.ps1 [-DryRun]`.
- Start: `scripts\stt\start.ps1` (foreground) or `-Background` (hidden, survives SSH, waits for /health). Stop: `scripts\stt\start.ps1 -Stop`. Other model: `-Model small`.
- Probe from devpc (Node 22 + ffmpeg): `node scripts/stt/probe.mjs --audio <input file> --start <s> --dur <s> --flush`.
- Measured 2026-12-06 (turbo, LLM not running): STT VRAM ~1.95 GB (nvidia-smi total 479 -> 2430 MiB); first partial ~1.2 s after audio starts; final after END_OF_AUDIO median ~0.24 s (0.15-0.97); final from silence alone median ~1.0 s (0.53-3.5); REST real-time factor 0.023 on 58 s, ~0.6 s wall for 5-7 s clips.
- Outside the root (Windows-managed): the firewall rule; registry key `HKCU\Software\Python\Astral\CPython3.12.16` written by the first `uv python install` (later runs pass `--no-registry`).
