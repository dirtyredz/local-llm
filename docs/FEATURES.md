# FEATURES

_Seeded at onboarding; fill as the project grows._

- **Daily 6:00 AM CT restart (2026-12-09):** Command Deck schedule `local-llm-gpubox-daily-restart` (devpc) runs `remote-daily-restart.ps1`, which waits until 06:00 Central then runs the box's `daily-restart.ps1`; the restart is skipped while a voice session is active (waits up to 10 min). After any reboot the five services return on their own (voice `/health` ok ~186 s after boot); see GOTCHAS.

- **CPU heat watch and per-minute CPU log (2026-12-09):** after the 12-09 incident (CPU ~100 C at idle, firmware-throttled to ~6% performance) the box logs CPU package/core temperature, package power, clock, Vcore, % performance/utility, CPU fan and AIO pump rpm, GPU temp/util/power, top 3 processes, new event 37 / WHEA events and NZXT CAM state, one row per minute (`logs\cpu\cpu-YYYYMMDD.csv`, 14 days), and Command Deck's `cpu-watch.ps1` (every 5 min from devpc) fails with temperature, pump rpm, load and the log file when the CPU is > 90 C or throttled at idle for 5 min. Install/uninstall and how to read the log: GOTCHAS "CPU sensors".

- **Skippy voice fine-tune experiment (S6):** `scripts/train/run-xtts-ft.ps1` trains an XTTS-v2 GPT fine-tune on the skippy dataset in one bounded window (LLM/TTS/voice stopped, always restored); retention keeps the best checkpoint of the newest 2 runs.
