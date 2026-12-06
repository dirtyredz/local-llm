---
id: dk-bded8e85
type: task
created: 2026-12-06
status: todo
since: 2026-12-06
area: tts
priority: P2
rank: w
parent:
fixes: []
blocked_by: []
relates: []
---
# One-word TTS babble: best-of-3 shortest candidate (12.5% remain)

After cd29857 one-word replies still babble 6/48 (12.5%) on skippy-ft (continuous run-on, no gap to catch). If the owner still hears the tail warble: synthesise 3 candidates for one-word texts and keep the shortest (+~0.5 s latency on those only), or route them to the zero-shot clone. See docs/GOTCHAS.md 'XTTS tail babble'. Measure with .tmp/tail/sweep.py style set: 12 words x4, STT extra-word count.
