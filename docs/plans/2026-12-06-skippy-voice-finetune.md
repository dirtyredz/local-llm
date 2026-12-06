# Plan: first Skippy-voice fine-tune experiment (S6)

Status: S6 run COMPLETE (2026-12-06): 6-epoch fine-tune trained, owner listen pending, nothing adopted. Mode: prototype.

## Owner asks (verbatim)
| # | Ask | Status |
|---|---|---|
| 5 | Fine-tuning tooling on gpubox (plan row 5 in `2026-12-06-local-llm-host.md`, Amendment 4) | Tooling smoke-tested (S1e). This plan is the first real run. |
| - | Local voice fully replaces ElevenLabs (owner priority via Skippy) | Fine-tune is a quality upgrade on the live TTS; must not break the 183 ms warm first-chunk bar. |

## Goal
Find out whether a fine-tune on the 95-item / 18.1 min skippy dataset sounds more like Skippy than today's zero-shot clone (XTTS-v2 + ref clip), **without** losing the voice latency bar. Output: a blind A/B the owner can listen to and a go/no-go.

## Which model: XTTS-v2 GPT fine-tune (F5-TTS dropped for now)
- F5 would likely sound closer (clone cosine 0.83-0.88 vs XTTS 0.76-0.77) but its warm first audio is ~996 ms vs XTTS 183 ms, so it cannot be the live voice-call engine. Fine-tuning it only helps quality for non-realtime use.
- XTTS-v2 is the live engine, streams, and has a working recipe (smoke passed: 4 clips, 2 steps, peak 10.36 GiB). A better XTTS checkpoint drops straight into the service.
- F5 fine-tune stays a later, optional experiment (smoke passed too) if the owner wants a "best quality" non-realtime voice.

## Steps
1. Dataset check (inline, ~10 min): spot-check ~10 of the 95 transcripts against audio (they are STT-generated; WER 0 only proves reproducibility). Hold out 8 clips + 12 fresh sentences as the test set, not trained on.
2. Train (box agent, one heavy job): XTTS recipe, 6 epochs, batch 2, checkpoint each epoch; `train\xtts-ft` venv.
3. Wire (light dev slice): `engines/xtts.py` loads a custom checkpoint path via a `-Checkpoint`/voice-folder option; default behaviour unchanged. Test on a second port or after swapping, never replacing the live default until the owner picks.
4. Compare (below), decide.

## VRAM and downtime (card 16.4 GB; today 13.1 GB used: LLM 8.7, TTS 5.6 peak, STT 2.4 incl. desktop)
- Training needs ~8-10 GB (unmeasured, smoke peak 10.36 GiB). It does not fit beside the LLM (8.7) or beside live TTS (5.6).
- Stop `local-llm-llm` and `local-llm-tts` for the training run; STT may stay (2.4 GB). **Downtime: TTS and LLM only, for the whole training window.** CD's voice A/B needs TTS, so run it when the owner is not testing: overnight (the box is idle), after telling Skippy and the CD lead, with a bounded start/stop script (`train\run-xtts-ft.ps1`, stops services, trains, always restarts services in a `finally`, then runs health check).
- Restart cost after: ~15 s TTS, ~3.4 min whole stack only if rebooted; services return in seconds individually (measured today).

## Time cost
- Unmeasured: 18 min of audio, 6 epochs is small; my estimate 20-60 min of training on this card, not a measured figure. First step is the 2-epoch timing run to get a real number before the full run. Wall-clock to a result: ~half a day of agent work (dataset spot-check, run script, checkpoint wiring, A/B render), training itself overnight.

## Blind A/B the owner can listen to
- Render the same 20 test sentences (8 held-out clip texts + 12 fresh, mixed length) with current clone vs fine-tune, same text, same loudness-normalised.
- The owner compares pairs blind and picks one per pair.
- Objective side checks (cheap, run by script): XTTS speaker-embedding cosine vs reference, STT round-trip WER, first-chunk latency of the fine-tuned checkpoint (must stay <= ~250 ms warm).
- Go = owner prefers fine-tune in majority of pairs AND latency bar holds AND no new artefacts (word skipping, mumbling) in WER check. Otherwise keep the zero-shot clone.

## Risks / cuts
- Overfit to 18 min of audio (artefacts on fresh text): mitigated by held-out fresh sentences and per-epoch checkpoints (pick the best epoch, not the last).
- Licenses unchanged: personal use only (XTTS CPML).
- Cut: no hyperparameter sweep, no LLM fine-tune, no F5 run in this slice.

## Validation
Metric: owner blind-A/B preference + latency bar + WER; method: blind comparison above; target: majority preference, first chunk <= 250 ms warm, WER no worse than clone. Baseline = current zero-shot clone measured in the same comparison.
