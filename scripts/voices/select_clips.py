"""Pick voice reference files for the skippy voice.

usage: python select_clips.py <wav16k> <wav24k> <outdir> <stt_url>
Speech chunks come from ffmpeg silencedetect (no music bed: gaps fall below -38 dB);
only the picked clips are transcribed, via the box STT service (POST /v1/audio/transcriptions).
Writes clips/*.wav (24 kHz + 16 kHz) and manifest.json.
"""
import json, sys, math, re, subprocess, uuid, urllib.request
from pathlib import Path
import numpy as np, soundfile as sf

wav16, wav24, out, stt = Path(sys.argv[1]), Path(sys.argv[2]), Path(sys.argv[3]), sys.argv[4]
clips_dir = out / "clips"; clips_dir.mkdir(parents=True, exist_ok=True)
a16, sr16 = sf.read(wav16, dtype="float32")
a24, sr24 = sf.read(wav24, dtype="float32")
total = len(a16) / sr16

log = subprocess.run(["ffmpeg", "-hide_banner", "-nostats", "-i", str(wav16), "-af",
                      "silencedetect=noise=-38dB:d=0.35", "-f", "null", "-"],
                     capture_output=True, text=True).stderr
starts = [float(x) for x in re.findall(r"silence_start: ([\d.]+)", log)]
ends = [float(x) for x in re.findall(r"silence_end: ([\d.]+)", log)]
# speech chunks = spans between a silence end and the next silence start
chunks = [(e, s) for e, s in zip(ends, starts[1:]) if s - e > 0.4]
if ends and starts and starts[0] > 0.4: chunks.insert(0, (0.0, starts[0]))

def db(x): return 20 * math.log10(max(float(x), 1e-6))
def rms(a): return float(np.sqrt(np.mean(a ** 2))) if len(a) else 0.0
def seg(t0, t1): return a16[int(t0 * sr16):int(t1 * sr16)]

def expressiveness(t0, t1):
    a = seg(t0, t1); fr = a[: len(a) // 320 * 320].reshape(-1, 320)
    d = np.array([db(rms(f)) for f in fr]); d = d[d > d.max() - 35]
    return float(d.std())

def candidates():
    for i in range(len(chunks)):
        for j in range(i, min(i + 12, len(chunks))):
            if j > i and chunks[j][0] - chunks[j - 1][1] > 1.2: break  # long pause: new topic
            yield max(0.0, chunks[i][0] - 0.15), min(total, chunks[j][1] + 0.15)

def pick(target, used, tol):
    best = None
    for t0, t1 in candidates():
        dur = t1 - t0
        if abs(dur - target) > tol or t0 < 60 or t1 > total - 60: continue
        if any(t0 < u1 and t1 > u0 for u0, u1 in used): continue
        e = int(0.12 * sr16); a = seg(t0, t1)
        edge = db(max(rms(a[:e]), rms(a[-e:])))
        if edge > -45: continue
        a24c = np.abs(a).max()
        if a24c > 0.95: continue  # clipping
        score = expressiveness(t0, t1) - 0.5 * abs(dur - target)
        if best is None or score > best[0]: best = (score, t0, t1, edge)
    return best

def transcribe(path):
    b = uuid.uuid4().hex; data = Path(path).read_bytes()
    body = (f'--{b}\r\nContent-Disposition: form-data; name="model"\r\n\r\nwhisper-1\r\n'
            f'--{b}\r\nContent-Disposition: form-data; name="file"; filename="c.wav"\r\nContent-Type: audio/wav\r\n\r\n').encode() \
        + data + f"\r\n--{b}--\r\n".encode()
    req = urllib.request.Request(stt.rstrip("/") + "/v1/audio/transcriptions", body,
                                 {"Content-Type": f"multipart/form-data; boundary={b}"})
    return json.load(urllib.request.urlopen(req, timeout=120))["text"].strip()

def write(name, t0, t1, edge):
    sf.write(clips_dir / f"{name}_24k.wav", a24[int(t0 * sr24):int(t1 * sr24)], sr24, subtype="PCM_16")
    p16 = clips_dir / f"{name}_16k.wav"
    sf.write(p16, seg(t0, t1), sr16, subtype="PCM_16")
    return dict(clip=f"clips/{name}_24k.wav", clip_16k=f"clips/{name}_16k.wav", start=round(t0, 2), end=round(t1, 2),
                duration=round(t1 - t0, 2), transcript=transcribe(p16), rms_db=round(db(rms(seg(t0, t1))), 1),
                edge_silence_db=round(edge, 1))

used, manifest = [], dict(source="reference.mp3", reference_sets={}, finetune_set=[])
for name, target, tol in (("ref_20s", 20, 3), ("ref_10s", 10, 1.5), ("ref_06s", 6, 1.0)):
    b = pick(target, used, tol)
    if not b: print(f"no candidate for {name}"); continue
    used.append(b[1:3]); manifest["reference_sets"][name] = write(name, b[1], b[2], b[3])
tot, n = 0.0, 0
while tot < 300:
    b = pick(14, used, 6)
    if not b: break
    used.append(b[1:3]); n += 1
    e = write(f"ft_{n:03d}", b[1], b[2], b[3]); manifest["finetune_set"].append(e); tot += e["duration"]
manifest["finetune_total_seconds"] = round(tot, 1)
gaps = [db(rms(seg(e, s))) for e, s in zip([c[1] for c in chunks], [c[0] for c in chunks[1:]]) if s - e > 0.3]
manifest["input"] = dict(duration=round(total, 1), speech_chunks=len(chunks),
                             speech_seconds=round(sum(b - a for a, b in chunks), 1),
                             gap_median_db=round(float(np.median(gaps)), 1), gap_p95_db=round(float(np.percentile(gaps, 95)), 1))
(out / "manifest.json").write_text(json.dumps(manifest, indent=2), encoding="utf-8")
print(json.dumps(manifest["input"]), "finetune", n, "clips", manifest["finetune_total_seconds"], "s")
