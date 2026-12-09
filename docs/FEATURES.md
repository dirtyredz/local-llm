# FEATURES

_Seeded at onboarding; fill as the project grows._

- **Daily 6:00 AM CT restart (2026-12-09):** Command Deck schedule `local-llm-gpubox-daily-restart` (devpc) runs `remote-daily-restart.ps1`, which waits until 06:00 Central then runs the box's `daily-restart.ps1`; the restart is skipped while a voice session is active (waits up to 10 min). After any reboot the five services return on their own (voice `/health` ok ~186 s after boot); see GOTCHAS.

- **Skippy voice fine-tune experiment (S6):** `scripts/train/run-xtts-ft.ps1` trains an XTTS-v2 GPT fine-tune on the skippy dataset in one bounded window (LLM/TTS/voice stopped, always restored); retention keeps the best checkpoint of the newest 2 runs.
