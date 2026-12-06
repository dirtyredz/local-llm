# local-llm

Sets up and runs the household local-LLM host: the GPU box **gpubox-os** (192.0.2.10).
It serves the local coding model and Command Deck's local voice brain (see command-deck dk-dcfec30a,
docs/plans/2026-12-05-local-voice-stack.md).

- Hardware: i9-13900K, 128 GB RAM, RTX 4080 16 GB (driver 560.94), Samsung 990 PRO 2 TB, Windows 10 Home, Wi-Fi.
- Access from devpc: `ssh user@192.0.2.10` (admin, PowerShell shell).
- Working directory on the box: `C:\local-llm\` (everything this project installs or stores lives there).
- Power: sleep, hibernate and hybrid sleep off; Wi-Fi power saving off (2026-12-06).
