# FEATURES

_Seeded at onboarding; fill as the project grows._

- **Skippy voice fine-tune experiment (S6):** `scripts/train/run-xtts-ft.ps1` trains an XTTS-v2 GPT fine-tune on the skippy dataset in one bounded window (LLM/TTS/voice stopped, always restored); retention keeps the best checkpoint of the newest 2 runs.
