# XTTS short-text cap (light)

Mode: prototype.

## Owner asks (verbatim, via Skippy brief 2026-12-09)
| # | Ask | Evidence |
|---|---|---|
| 1 | "engines/xtts.py: the length cap is too loose for very short texts. Tighten it for texts of <=3 words, e.g. so 'Skippy here.' caps around 1.3 s instead of 2.4 s ... Add a cheap test, and optionally a local STT check ... Deploy to gpubox ... outside any active voice session" | `short_text_cap` = 0.7 + 0.05 x len (1.3 s for "Skippy here."); `scripts/voice/tts/test_short_cap.py` passes on the box; deployed with voice sessions 0 |
| 2 | "Find what runs on gpubox around 3 AM ... Report ... Read-only investigation" | Reported to Skippy; no change made |

## Validation
Metric: share of "Skippy here." renders whose local-STT transcript is not exactly the line (or that run past 0.6 s + 0.12 s/char). Method: `scripts/voice/tts/short_line_check.py "Skippy here." 20` on gpubox (live TTS + STT, sessions 0). Baseline on the pre-change engine (same box, same voice): 4/20 bad (docs/plans/evidence/xtts-short-cap-before.txt). After: 0/20 (xtts-short-cap-after.txt). Target: 0 bad of 20. Not an independent validator run; the same script measured both, 20 samples each.
