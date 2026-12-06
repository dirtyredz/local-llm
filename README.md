# local-llm

Sets up and runs the household local-LLM host: the GPU box **gpubox-os** (192.0.2.10).
It serves the local coding model and Command Deck's local voice brain (see command-deck dk-dcfec30a,
docs/plans/2026-12-05-local-voice-stack.md).

- Hardware: i9-13900K, 128 GB RAM, RTX 4080 16 GB (driver 560.94), Samsung 990 PRO 2 TB, Windows 10 Home, Wi-Fi.
- Access from devpc: `ssh user@192.0.2.10` (admin, PowerShell shell).
- Working directory on the box: `C:\local-llm\` (everything this project installs or stores lives there).
- Power: sleep, hibernate and hybrid sleep off; Wi-Fi power saving off (2026-12-06).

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
