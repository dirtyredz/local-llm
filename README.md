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

## Text-to-speech (TTS, port 8082)

- URL: `http://192.0.2.10:8082` (LAN only: firewall rule "local-llm TTS TCP 8082", `scripts/network/tts-rule.ps1`; tailnet via the existing "local-llm tailnet" rule).
  - `POST /v1/audio/speech` `{"model": any, "input": text, "voice": "skippy", "response_format": "pcm"}`: chunked raw PCM s16le mono; the rate is in the `X-Sample-Rate` response header (24000 for both engines, no resampling). A client disconnect stops synthesis. Only `pcm` is accepted.
  - `GET /health`: 200 `{engine, voices, sample_rate}` when loaded and warmed up, 503 while loading.
- Engines (one resident at a time, `-Engine`): **xtts** = XTTS-v2 via coqui-tts 0.28.0 (default, running); **f5** = F5-TTS v1 Base 1.2.0 (challenger). `scripts/tts/server.py` only loads the engine, prepares voices and streams; synthesis is the upstream streaming code (`engines/<name>.py`).
- Licenses (personal use only, both non-commercial): XTTS-v2 weights = Coqui Public Model License 1.0.0 (non-commercial; code MPL-2.0); F5-TTS v1 Base weights = CC-BY-NC-4.0 (code MIT), Vocos vocoder MIT.
- Voices: `C:\local-llm\voices\<id>\ref.wav` (mono clip, 6-20 s of one speaker) + `ref.txt` (its exact transcript; F5 needs it). `voice` in the request = the folder name. Restart the service after changing a clip. Audio is never committed.
- Files: everything under `C:\local-llm\tts\` (uv in `bin\`, CPython 3.12 in `python\`, one venv per engine `venv-xtts\` / `venv-f5\`, models in `models\{XTTS-v2,F5-TTS,vocos-mel-24khz}\`, caches in `cache\`/`hf\`, `tmp\`, logs in `logs\`, sample WAVs in `samples\`).
- Install: `scripts\tts\install.ps1 [-Engine xtts,f5] [-DryRun]`. Firewall: `scripts\network\tts-rule.ps1 [-DryRun]`.
- Start: `scripts\tts\start.ps1 [-Engine xtts|f5]` (foreground) or `-Background` (hidden, survives SSH, waits for /health). Stop: `scripts\tts\start.ps1 -Stop`.
- Probe from devpc (Node 22 + ffmpeg): `node scripts/tts/probe.mjs --out .tmp/tts-probe --stt http://192.0.2.10:8081 [--runs 3] [--cancel-after-first]` (first-chunk latency, WAVs, STT round-trip word error rate).
- Measured 2026-12-06 from devpc (Wi-Fi box, STT warm, LLM not running), temporary 12 s Skippy voice reference, 3 sentences (18/77/174 chars) x 3 runs:

  | Engine | First PCM chunk, warm | First request after idle (>= ~20 s) | Real-time factor (long) | STT round-trip WER | VRAM (total, STT ~2.4 GB incl. desktop) | Launch -> /health 200 |
  |---|---|---|---|---|---|---|
  | XTTS-v2 | median 183 ms (169-214) | 243-557 ms | 0.18 | 0 / 9 | 4.65 GB loaded, 5.56 GB peak after synthesis (~3.1 GB) | 12-18 s |
  | F5-TTS (NFE 32) | median 996 ms (963-1214) | - | 0.25 | 0 / 9 | 3.6 GB (~1.2 GB) | ~30 s |

  Clone check (cosine similarity of XTTS speaker embeddings vs the reference; 58 built-in non-clone XTTS voices score max 0.525, median 0.181): XTTS outputs 0.76-0.77, F5 outputs 0.83-0.88 for sentences >= 4 s (both ~0.49 for the 1 s sentence, too short to score). The voice-quality verdict is the owner's blinded A/B.
- Outside the root (Windows-managed): the firewall rule; GPU shader cache `%LOCALAPPDATA%\D3DSCache` (driver). `uv python install` runs with `--no-registry`.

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
