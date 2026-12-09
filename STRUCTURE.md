# STRUCTURE

local-llm: scripts and docs that set up and run the household LLM host (GPU box gpubox-os). No application code; the box's files live under `C:\local-llm\`.

## Layout
- `scripts/owner/` — owner-run step wrapper + templates (copied verbatim from the harness).
- `scripts/host/` — box preparation: `prepare.ps1` (folders, host snapshot, sleep/hibernate/Wi-Fi power checks), `install-uv.ps1` (the one pinned uv, SHA-256 checked, into `bin\uv`; stt/tts/voice installers call it).
- `scripts/serving/` — llama-server: `install.ps1` (pinned llama.cpp + GGUF, SHA-256 verified), `start.ps1` (foreground or hidden launch).
- `scripts/voice/` — the voice areas (`stt/`, `tts/`, `voices/`, `livekit/`), each below.
- `scripts/voice/stt/` (voice area) — speech-to-text service: install/start scripts, `server.py` (WhisperLive bridge), `probe.mjs` (LAN probe client), `requirements.txt`.
- `scripts/voice/tts/` (voice area) — text-to-speech service: install/start scripts, `server.py` (one-engine streaming server, port 8082), `engines/` (XTTS-v2, F5-TTS wrappers); `start.ps1 -Checkpoint <run folder> -Port 8083 [-MaxSecPerChar 0.15]` loads a fine-tuned XTTS checkpoint on a second instance, `requirements-<engine>.txt`, `probe.mjs` (LAN latency/STT round-trip probe).
- `scripts/network/` — `lan-rule.ps1` (ONE parameterised LAN [+ tailnet] Windows Firewall allow rule per call: `-Name -Port [-Protocol] [-LocalAddress] [-Tailnet] [-Program] [-Remove]`; the LLM 8080, STT 8081, TTS 8082, voice 4390 and LiveKit TCP/UDP invocations are listed in its header and the README; installers call it), `tailscale.ps1` (installs Tailscale and adds the tailnet rule).
- `scripts/service/` — boot services (WinSW): `install.ps1` (pinned WinSW, registers `local-llm-{stt,tts,llm,livekit}`, `-Service` for a subset; `-Service voice` registers `local-llm-voice` Stopped/Manual, `-Service voice -Finalize` makes it delayed-auto), `uninstall.ps1` (rollback, `-Service` likewise), `run.ps1` (service entry: load order, stale-instance stop, log trim, then the area's `start.ps1` in the foreground (tts: the `skippy-ft` fine-tune + `-MaxSecPerChar 0.15` when `ttsmodelsskippy-ftbest_model.pth` exists); LiveKit: keys from the secrets env, then `livekit-server.exe`; voice: venv python `-m voice_service.main serve`), `voice-install.ps1` (S1h host prep: uv via `host\install-uv.ps1`, `voice.env` secret, dirs, firewall via `network\lan-rule.ps1`, service), `gpu-clock.ps1` (admin: GPU clock floor now + SYSTEM startup task, `-Undo`).
- `scripts/service/daily-restart.ps1` (runs on the box) + `remote-daily-restart.ps1` (runs on devpc from the Command Deck schedule `local-llm-gpubox-daily-restart`): the 6:00 AM America/Chicago restart; skips while voice `/health` shows sessions > 0. `scripts/health/cpu-watch.ps1` + `cpu-collect.ps1`: the CPU throttle/heat alert (devpc schedule, box collector).
- `scripts/voice/livekit/` (voice area) — `install.ps1`: pinned native livekit-server (SHA-256), key pair in `C:\local-llm\config\secrets\livekit.env` (ACL-restricted), `livekit.yaml`, then the firewall rule and the `local-llm-livekit` service.
- `scripts/health/` — `check.ps1`: /health + one real request per service, LiveKit `GET /`, voice `/health` (SKIP while undeployed), `-Local` adds service, GPU, power and process-path checks.
- `scripts/voice/voices/` (voice area) — voice-reference tools: `prepare-clips.ps1` + `select_clips.py` (reference files + transcripts; devpc, writes to gitignored `.tmp/voices/`), `pick-ref.ps1` (measured reference-clip pick, devpc) + `score_refs.py` (XTTS speaker-encoder scoring, runs on the box). `ab-sentences.txt` (test sentences).
- `scripts/benchmark/` — `run.ps1` (combined voice + coding benchmark from devpc) + `llm.mjs` (one streamed coding request with server timings); `llm-sweep.ps1` (on the box: LLM tuning sweep per n-cpu-moe/ctx/moe-cache/slots, stops and restarts `local-llm-llm`); `coding-probe.mjs` (from devpc: tool-call round trip, thinking off vs on).
- `scripts/train/` — fine-tuning tooling (S1e, box files under `C:\local-llm\train\`): `install-unsloth.ps1` + `requirements-unsloth.txt` + `smoke_llm.py` (Unsloth QLoRA venv, 1-step smoke), `install-tts-ft.ps1` + `requirements-{xtts,f5}-ft.txt` + `xtts_ft.py` (XTTS-v2 Coqui GPT recipe and F5-TTS finetune_cli venvs, few-step smokes), `prepare-dataset.ps1` + `build_dataset.py` (devpc: skippy inputs + segments + box-STT transcripts -> LJSpeech/Coqui/F5 training set, copied to the box). S6 voice fine-tune experiment: `run-xtts-ft.ps1` (bounded run: stops LLM+TTS, trains, always restarts and health-checks), `split-heldout.py` (8 clips out of training -> `heldout.txt`), `check-transcripts.py` (second-model transcript check -> `mismatches.csv`).
- `docs/` — living docs: ARCHITECTURE, DECISIONS, FEATURES, GOTCHAS, ROADMAP, BACKLOG (pointer to Docket).
- `docs/plans/` — plans (Owner asks table first).
- `docs/items/` — Docket work items (use `dk` only).
- `.tmp/` — scratch and logs (gitignored).

Box scripts run ON the box from `C:\local-llm\scripts\<area>\` (copied with scp; the box has no git), take a fixed `-Root C:\local-llm` instead of a repo root, support `-DryRun`, log to `C:\local-llm\logs\` and end with `OK` / `FAILED (exit N)`. Each carries the same ~20-line inline run block; there is no shared module.

Last full review: none.
