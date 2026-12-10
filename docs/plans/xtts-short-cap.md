# XTTS short-text cap (light)

Mode: prototype.

## Owner asks (verbatim, via Skippy brief 2026-12-09)
| # | Ask | Evidence |
|---|---|---|
| 1 | "engines/xtts.py: the length cap is too loose for very short texts. Tighten it for texts of <=3 words, e.g. so 'Skippy here.' caps around 1.3 s instead of 2.4 s ... Add a cheap test, and optionally a local STT check ... Deploy to gpubox ... outside any active voice session" | `short_text_cap` = 0.7 + 0.05 x len (1.3 s for "Skippy here."); `scripts/voice/tts/test_short_cap.py` passes on the box; deployed with voice sessions 0 |
| 2 | "Find what runs on gpubox around 3 AM ... Report ... Read-only investigation" | Reported to Skippy; no change made |

## Validation
Metric: share of "Skippy here." renders whose local-STT transcript is not exactly the line (or that run past 0.6 s + 0.12 s/char). Method: `scripts/voice/tts/short_line_check.py "Skippy here." 20` on gpubox (live TTS + STT, sessions 0). Baseline on the pre-change engine (same box, same voice): 4/20 bad (docs/plans/evidence/xtts-short-cap-before.txt). After: 0/20 (xtts-short-cap-after.txt). Target: 0 bad of 20. Not an independent validator run; the same script measured both, 20 samples each.

## Round 2 (after the validator's FAIL on the cap-only build, 2/20 bad)
Residual babble starts ~0.3 s after the words, before the 1.3 s cap. Added to xtts.py for 2-3 word texts: end the stream after 0.25 s of silence once `0.04 s/char + 0.3 s` have played (`SHORT_SILENCE_S`, `SHORT_MIN_S_PER_CHAR`, `SHORT_MIN_FLOOR_S`). Developer's own check on the live service (voice sessions 0): "Skippy here." 0/30 bad, "On it." 0/15, "Got it." 0/15, "Hello there, boss." 0/10 (raw: evidence/xtts-short-cap-round2-developer.txt). "Okay." (one word, untouched path) 1/10. Independent re-validation: the validator's old-cap baseline (5/20 "Skippy here.", docs/plans/evidence/xtts-short-cap-validator.md) is reused; only the new build is re-measured.

## Sign-off record
Validator (independent, interleaved, sessions 0), "Skippy here.": baseline 89a728a 5/20 bad, cap-only 51c73df 2/20, final 3927029 2/30; other short lines 0 bad, no clipped words (docs/plans/evidence/xtts-short-cap-validator.md). The plan's target (0 bad) is NOT met. **Owner waiver (relayed by Skippy, 2026-12-10 1:06 AM CT): ship; the owner waives the 0-bad target and accepts ~25% -> ~7% bad renders as a step.** The remaining ~7% (babble that runs on with no pause, stopped only by the 1.3 s cap; a tighter cap would clip slow natural greetings ending up to 1.20 s) is filed as a Docket follow-up.
