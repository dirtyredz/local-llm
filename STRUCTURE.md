# STRUCTURE

local-llm: scripts and docs that set up and run the household LLM host (GPU box gpubox-os). No application code; the box's files live under `C:\local-llm\`.

## Layout
- `scripts/owner/` — owner-run step wrapper + templates (copied verbatim from the harness).
- `scripts/<area>/<verb>.ps1` — checked-in box setup/ops scripts (`-DryRun`, end OK/FAILED).
- `scripts/tts/` — text-to-speech service: install/start scripts, `server.py` (one-engine streaming server, port 8082), `engines/` (XTTS-v2, F5-TTS wrappers), `requirements-<engine>.txt`, `probe.mjs` (LAN latency/STT round-trip probe).
- `scripts/network/` — Windows Firewall rules (`tts-rule.ps1`: port 8082).
- `docs/plans/` — plans (Owner asks table first).
- `docs/items/` — Docket work items (use `dk` only).
- `.tmp/` — scratch and logs (gitignored).

Last full review: none (no code yet).
