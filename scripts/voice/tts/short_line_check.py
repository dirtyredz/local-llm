"""Short-line TTS check ON the box (STT venv python, no Claude tokens): synthesise a short line N times via the
TTS service (:8082), transcribe each with the local STT (:8081) and report duration + whether the transcript
is the line. Usage: python short_line_check.py [text] [n]. Run only while voice /health sessions == 0."""
import http.client
import io
import json
import re
import sys
import time
import uuid
import wave

import numpy as np

TEXT = sys.argv[1] if len(sys.argv) > 1 else "Skippy here."
N = int(sys.argv[2]) if len(sys.argv) > 2 else 20
words = re.findall(r"[a-z]+", TEXT.lower())


def synth():
    c = http.client.HTTPConnection("127.0.0.1", 8082, timeout=120)
    c.request("POST", "/v1/audio/speech", json.dumps({"input": TEXT, "voice": "skippy", "response_format": "pcm"}),
              {"Content-Type": "application/json"})
    pcm = c.getresponse().read()
    c.close()
    return np.frombuffer(pcm, dtype="<i2")


def transcribe(pcm):
    x = np.interp(np.arange(0, len(pcm), 1.5), np.arange(len(pcm)), pcm.astype(np.float32)).astype("<i2")  # 24k -> 16k
    buf = io.BytesIO()
    with wave.open(buf, "wb") as w:
        w.setnchannels(1), w.setsampwidth(2), w.setframerate(16000), w.writeframes(x.tobytes())
    b = uuid.uuid4().hex
    body = (f'--{b}\r\nContent-Disposition: form-data; name="file"; filename="a.wav"\r\nContent-Type: audio/wav\r\n\r\n').encode() \
        + buf.getvalue() + (f'\r\n--{b}\r\nContent-Disposition: form-data; name="model"\r\n\r\nwhisper-1\r\n--{b}--\r\n').encode()
    c = http.client.HTTPConnection("127.0.0.1", 8081, timeout=120)
    c.request("POST", "/v1/audio/transcriptions", body, {"Content-Type": f"multipart/form-data; boundary={b}"})
    out = json.loads(c.getresponse().read())
    c.close()
    return out.get("text", "")


bad = 0
for i in range(N):
    pcm = synth()
    dur = len(pcm) / 24000
    heard = transcribe(pcm)
    got = re.findall(r"[a-z]+", heard.lower())
    ok = got[:len(words)] == words and len(got) <= len(words) + 0 and dur <= 0.6 + 0.12 * len(TEXT)
    bad += not ok
    print(f"{i:2d} {dur:4.2f}s {'ok ' if ok else 'BAD'} {heard!r}")
    time.sleep(0.3)
print(f"bad {bad}/{N}")
