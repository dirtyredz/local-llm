# Plan: TTS keep-warm yields to a waiting request (dk-946526a2)
Mode: prototype. Approved by Skippy 2026-12-10 (diagnosis in docs/items/dk-946526a2.md note).

## Owner asks (verbatim, from dk-946526a2)
| # | Ask | Closure |
|---|-----|---------|
| 1 | "Identify whether this is keep-warm or something else" | Answered: keep-warm (5 s, full "Okay."), 1/min sampling aliasing; note on dk-946526a2. |
| 2 | "check against the 3 AM greeting delay (greeting first-chunk 10-19 s on 12-9 night) and the TTS GPU-lock theory" | Answered: on 12-09 keep-warm synths ran ~4 s (60-68 per 10 min vs 111), so a greeting waited 5.2-8.6 s on the lock. Fix: b79582d keep-warm yields; slow synths logged. Cause of the slow GPU that night stays unknown (no GPU columns then). |

## Chosen scope
Keep-warm stops after its current chunk when `Service.waiting` > 0; warns when a keep-warm synth takes > 2 s. Nothing else.

## Validation
Validation: none for the code (stub test scripts/voice/tts/test_keepwarm_yield.py proves yield and warning deterministically; no GPU needed). Outcome (a greeting never waits seconds on the lock) is measurable only after deploy and needs a slow-GPU night: named post-apply check = grep the TTS service log for `keep-warm synthesis took` / `yielded to a waiting request` and `first chunk ... waiting for the GPU lock` (max wait). Baseline: normal nights max lock wait 78-375 ms (12-06..08); 12-09 had 3 waits > 1 s, max 8656 ms.
Post-apply so far (deployed 16:30 CT 12-10, voice sessions 0): 40 jittered "Skippy here." requests, all ok, lock wait p50/p90/max 0 ms, 0 yielded lines (the yield path was not hit live; covered by the stub test), 0 slow-synth warnings. The post-apply check stays open until a slow-GPU event or the next greeting data is seen.
