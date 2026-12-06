# STRUCTURE

local-llm: scripts and docs that set up and run the household LLM host (GPU box gpubox-os). No application code; the box's files live under `C:\local-llm\`.

## Layout
- `scripts/owner/` — owner-run step wrapper + templates (copied verbatim from the harness).
- `scripts/<area>/<verb>.ps1` — checked-in box setup/ops scripts (`-DryRun`, end OK/FAILED).
- `docs/plans/` — plans (Owner asks table first).
- `docs/items/` — Docket work items (use `dk` only).
- `.tmp/` — scratch and logs (gitignored).

Last full review: none (no code yet).
