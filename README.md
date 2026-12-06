# local-llm

Sets up and runs the household local-LLM host: the GPU box **gpubox-os** (192.0.2.10).
It serves the local coding model and Command Deck's local voice brain (see command-deck dk-dcfec30a,
docs/plans/2026-12-05-local-voice-stack.md).

- Hardware: i9-13900K, 128 GB RAM, RTX 4080 16 GB (driver 560.94), Samsung 990 PRO 2 TB, Windows 10 Home, Wi-Fi.
- Access from devpc: `ssh user@192.0.2.10` (admin, PowerShell shell).
- Working directory on the box: `C:\local-llm\` (everything this project installs or stores lives there).
- Power: sleep, hibernate and hybrid sleep off; Wi-Fi power saving off (2026-12-06).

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
