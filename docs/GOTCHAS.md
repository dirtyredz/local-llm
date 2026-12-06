# GOTCHAS

_Seeded at onboarding; fill as the project grows._

## STT (8081)
- **WhisperLive finals come from its own repetition endpointer**: a partial becomes final after it repeats `same_output_threshold` times unchanged (upstream default 10 = ~3.5 s after speech ends; we default to 3 = median ~1 s, worst ~3.5 s when punctuation flips). For snappy turn-taking the client should send `END_OF_AUDIO` when its own VAD ends the turn (final in ~0.2 s), which closes that stream.
- **First partial needs >= 1 s of audio** (WhisperLive waits for a 1 s chunk), so partials start ~1.2 s in.
- **cuBLAS for CTranslate2 on Windows comes from the `nvidia-cublas-cu12` wheel** (pinned 12.6 for driver 560); `server.py` adds its `bin` to the DLL search path before importing ctranslate2. cuDNN 9 ships inside the ctranslate2 wheel.
- **Per-process VRAM shows `[N/A]` on WDDM**; measure STT by total `memory.used` before/after load.
- **`small` mishears domain words** ("dots" for "darts"); `distil-large-v3` inserted words; `large-v3-turbo` had no errors on the test excerpts beyond the invented name, at ~1.95 GB.
