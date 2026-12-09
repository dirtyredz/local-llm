# gpubox: reboot recovery, daily 6 AM restart, CPU watch + log

## Owner asks (verbatim)
| # | Ask |
|---|---|
| 1 | "ensure voice recovers after a restart" |
| 2 | "i want a daily machine restart at 6am" |
| 3 | "monitore the cpu temps and load if we fall into this situation again i want to be alerted" |
| 4 | "i also want the issue on gpubox researched and loggin in place to identify when a future case happens" |

## Chosen scope
Built: five services reach Running unaided after a reboot (delayed-auto, verified); `scripts/service/daily-restart.ps1` (box, skips while voice sessions > 0) and `remote-daily-restart.ps1` (devpc, schedule `local-llm-gpubox-daily-restart`, cron 11:00 UTC, waits to 06:00 Central); `scripts/health/cpu-watch.ps1` (devpc schedule `local-llm-gpubox-cpu-watch`, every 5 min, FAILED on idle throttle or temp > 90 C sustained 5 min) + `cpu-collect.ps1`; per-minute CPU CSV log (`cpu-log.ps1`, PawnIO + LibreHardwareMonitorLib, 14-day retention). Research: `docs/plans/gpubox-cpu-throttle-diagnosis.md`. Deferred: BIOS/cooler actions (owner, physical).

## Validation
- **Claim:** (a) after a hands-off reboot all five `local-llm-*` services reach Running and voice `/health` reports `status: ok`; the CPU logger task writes a `start (boot ...)` row and per-minute rows on its own. (b) `daily-restart.ps1` skips the restart while a voice session is active and restarts when none is. (c) A forced alert run of `cpu-watch.ps1` ends FAILED with temperature, load, since-when, host and the log path in its message and reaches Skippy as a Command Deck schedule incident.
- **Metric:** (a) seconds from boot to `/health` ok (baseline measured earlier today: 186 s after boot, 129 s to services Running); logger boot row present. (b) log line SKIP vs the `shutdown` call. (c) exit code 2 + message text + incident.
- **Method:** (a) reboot gpubox with nobody touching it (approved), poll from devpc. (b) join a LiveKit room as a test participant against the voice service (see README, `lk room join`) so `/health` shows `sessions` > 0, run `daily-restart.ps1 -WaitMinutes 1` (without -DryRun it would reboot: use `-DryRun`-free only in the no-session case and replace `shutdown` by checking the log line; do NOT let it reboot while the session test runs; for the "no session" branch use -DryRun and the earlier real reboot as evidence); no real calls, no prod data, no real credentials. (c) create a temporary Command Deck schedule (mcp__command_deck__schedule_job; engine task-scheduler, machine devpc, principal devpc-owner-interactive, profile devpc-default) that runs `cpu-watch.ps1 -ThresholdC 20 -SustainMin 0`, run-now, confirm FAILED run + incident, then delete the temporary schedule. Ask Skippy to confirm the incident arrived.
- **Target:** (a) all five Running and `/health` ok within 300 s of boot, logger rows present; (b) SKIP logged with a session active; (c) FAILED with the full message, incident raised.
- **Baseline:** pre-change SHA = 5f4cb81-era state before today's scripts: the earlier services-by-hand situation; this change adds no behaviour to services, so baseline for (a) is today's 08:35 boot (89-129 s) and for (b)/(c) "no such mechanism existed" (not measurable). Pre-change SHA: `6bcc72b`; after SHA: current HEAD.

## Validation amendment (2026-12-09, after round-1 validator INCONCLUSIVE and round-2 sign-off)
The Method above cannot be run as written: a LiveKit test participant cannot raise voice /health sessions (only Command Deck opens sessions, and testing in production is forbidden by the 2026-11-25 ruling), and subagents cannot call schedule_job. Amended methods, same Claims and Targets:
- (b) point `daily-restart.ps1 -HealthUrl` at an injected fake health endpoint (HttpListener on the box, port 4391, returns sessions:1); expect the log line "SKIP restart" and no reboot; with sessions:0 use -DryRun only.
- (c) the validator runs `cpu-watch.ps1 -ThresholdC 20 -SustainMin 0` directly (exit 2 and message with host, temperature, load, since-when, log path). Delivery as a Command Deck incident was proven by the lead creating a temporary schedule and run-now (9:52:06 CT, failed exit 2); Skippy, an independent actor, confirmed incident a95ba2da (schedule-outcome) in its mailbox at 9:52:44 CT. The validator does not re-run that leg.
- (d) pump alert: seeded fake log dir (`cpu-collect.ps1 -LogDir`), 1 zero row = healthy, 3 zero rows = FAILED.
- (a) as before (second reboot on HEAD).
