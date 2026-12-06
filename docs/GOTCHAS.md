# GOTCHAS

_Seeded at onboarding; fill as the project grows._

## TTS (8082)
- **coqui-tts 0.28.0 needs `transformers==5.20.2`**: with 5.26 XTTS streaming crashes (`past_key_values` is None in `gpt_inference.py`). It also imports `six` without declaring it. Both pinned in `requirements-xtts.txt`.
- **`uv --torch-backend cu126` resolves every torch-family package from the PyTorch index**, which has no Windows `torchcodec` 0.7 wheel; `requirements-f5.txt` takes the PyPI wheel by URL + hash.
- **First request after ~20 s idle is slower** (XTTS first chunk 243-557 ms vs ~180 ms back-to-back); cause not isolated (GPU clock ramp or Wi-Fi). A keep-warm ping would hide it if the voice path needs it.
- **F5-TTS first chunk = the whole first text batch** (upstream splits a short first batch, then synthesises it fully): ~1 s at NFE 32. Fewer ODE steps would cut it (untested).
- **`start.ps1 -Background` logs twice**: the launcher writes `tts-start-<t>.log`, the hidden server writes the next-second `tts-start-<t+1>.log`; read the later-named one for server errors.
- **Per-process VRAM shows `[N/A]` on WDDM**: measure the engine by total `memory.used` before/after load and after a synthesis (PyTorch keeps its cache).
