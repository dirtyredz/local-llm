"""Fast gate: the XTTS short-text cap. Needs no GPU or torch (stubs them). Run: python test_short_cap.py"""
import os
import sys
import types

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
for name in ("torch", "TTS", "TTS.tts", "TTS.tts.configs", "TTS.tts.configs.xtts_config", "TTS.tts.models", "TTS.tts.models.xtts"):
    sys.modules[name] = types.ModuleType(name)
sys.modules["TTS.tts.configs.xtts_config"].XttsConfig = object
sys.modules["TTS.tts.models.xtts"].Xtts = object
from engines import xtts  # noqa: E402

PER_CHAR = 0.15  # the service's -MaxSecPerChar

greeting = xtts.short_text_cap("Skippy here.")
assert abs(greeting - 1.3) < 1e-9, greeting
assert greeting < xtts.CAP_FLOOR_S + PER_CHAR * len("Skippy here."), "must be tighter than the generic cap (2.4 s)"
for t in ("Hello there friend.", "Good morning, boss."):  # 3 words stay roomy enough for natural speech (>= 0.06 s/char + 0.5)
    assert xtts.short_text_cap(t) >= 0.06 * len(t) + 0.5 or len(t) < 12, t
assert xtts.short_text_cap("Hello there friend.") < xtts.CAP_FLOOR_S + PER_CHAR * len("Hello there friend.")
print("OK")
