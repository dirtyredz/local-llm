"""Build the Skippy voice fine-tune set (runs on devpc, called by prepare-dataset.ps1).

usage: python build_dataset.py <voices_dir> <out_dir> <stt_url> <box_data_dir> [--no-segment] [--min 2] [--max 15]
<voices_dir> is scripts/voice/voices/prepare-clips.ps1's output (manifest.json, clips/, wav/skippy_{16,24}k.wav).
1. The manifest's fine-tune clips (ft_*), kept with their manifest transcripts; each is re-transcribed by
   the box STT for an agreement check (word error rate of STT now vs manifest).
2. Unless --no-segment: the rest of the input (minus the ft and reference clips and the first/last
   60 s) cut at ffmpeg silencedetect pauses into min..max s segments, transcribed by the box STT.
Writes <out_dir>/wavs/*.wav (24 kHz mono PCM16) and:
  metadata.csv        LJSpeech (id|text|normalized_text, no header)
  metadata_train.csv / metadata_eval.csv   Coqui XTTS recipe (audio_file|text|speaker_name, relative paths)
  metadata_f5.csv     F5-TTS prepare_csv_wavs input (audio_file|text, absolute paths on the box)
  dataset.json        per-clip source/start/end/duration/text + the agreement summary
"""
import argparse, json, math, re, subprocess, urllib.request, uuid
from pathlib import Path
import numpy as np, soundfile as sf

p = argparse.ArgumentParser()
p.add_argument("voices"); p.add_argument("out"); p.add_argument("stt"); p.add_argument("box_data")
p.add_argument("--no-segment", action="store_true")
p.add_argument("--min", type=float, default=2.0); p.add_argument("--max", type=float, default=15.0)
a = p.parse_args()
voices, out = Path(a.voices), Path(a.out)
(out / "wavs").mkdir(parents=True, exist_ok=True)
manifest = json.loads((voices / "manifest.json").read_text(encoding="utf-8"))
a16, sr16 = sf.read(voices / "wav" / "skippy_16k.wav", dtype="float32")
a24, sr24 = sf.read(voices / "wav" / "skippy_24k.wav", dtype="float32")
total = len(a16) / sr16


def wav_bytes(x, sr):
    import io
    b = io.BytesIO(); sf.write(b, x, sr, format="WAV", subtype="PCM_16"); return b.getvalue()


def transcribe(data):
    b = uuid.uuid4().hex
    body = (f'--{b}\r\nContent-Disposition: form-data; name="model"\r\n\r\nwhisper-1\r\n'
            f'--{b}\r\nContent-Disposition: form-data; name="file"; filename="c.wav"\r\nContent-Type: audio/wav\r\n\r\n').encode() \
        + data + f"\r\n--{b}--\r\n".encode()
    req = urllib.request.Request(a.stt.rstrip("/") + "/v1/audio/transcriptions", body,
                                 {"Content-Type": f"multipart/form-data; boundary={b}"})
    return json.load(urllib.request.urlopen(req, timeout=120))["text"].strip()


def words(t): return re.sub(r"[^a-z0-9' ]+", " ", t.lower()).split()


def wer(ref, hyp):
    r, h = words(ref), words(hyp)
    d = list(range(len(h) + 1))
    for i in range(1, len(r) + 1):
        prev, d[0] = d[0], i
        for j in range(1, len(h) + 1):
            prev, d[j] = d[j], min(d[j] + 1, d[j - 1] + 1, prev + (r[i - 1] != h[j - 1]))
    return d[len(h)] / max(1, len(r))


clips, agreement, skipped = [], [], []
taken = [(c["start"], c["end"]) for c in manifest["reference_sets"].values()]  # references stay out of training
for c in manifest["finetune_set"]:
    taken.append((c["start"], c["end"]))
    if c["duration"] > a.max: skipped.append(c["clip"]); continue
    stt_now = transcribe((voices / c["clip_16k"]).read_bytes())
    agreement.append(dict(clip=c["clip"], wer=round(wer(c["transcript"], stt_now), 3), manifest=c["transcript"], stt=stt_now))
    clips.append(dict(source="manifest-ft", start=c["start"], end=c["end"], text=c["transcript"]))

if not a.no_segment:
    log = subprocess.run(["ffmpeg", "-hide_banner", "-nostats", "-i", str(voices / "wav" / "skippy_16k.wav"), "-af",
                          "silencedetect=noise=-38dB:d=0.35", "-f", "null", "-"], capture_output=True, text=True).stderr
    starts = [float(x) for x in re.findall(r"silence_start: ([\d.]+)", log)]
    ends = [float(x) for x in re.findall(r"silence_end: ([\d.]+)", log)]
    chunks = [(e, s) for e, s in zip(ends, starts[1:]) if s - e > 0.4]
    segs, cur = [], None
    for c0, c1 in chunks:  # greedy merge of speech chunks, never across a long pause or past --max
        if cur and (c0 - cur[1] > 1.2 or c1 - cur[0] > a.max - 0.3): segs.append(cur); cur = None
        cur = (cur[0], c1) if cur else (c0, c1)
    if cur: segs.append(cur)
    for s0, s1 in segs:
        t0, t1 = max(0.0, s0 - 0.15), min(total, s1 + 0.15)
        if not a.min <= t1 - t0 <= a.max or t0 < 60 or t1 > total - 60: continue
        if any(t0 < u1 and t1 > u0 for u0, u1 in taken): continue
        text = transcribe(wav_bytes(a16[int(t0 * sr16):int(t1 * sr16)], sr16))
        if len(words(text)) < 2: continue
        clips.append(dict(source="segment", start=round(t0, 2), end=round(t1, 2), text=text))

clips.sort(key=lambda c: c["start"])
for i, c in enumerate(clips, 1):
    c["id"] = f"skippy_{i:04d}"; c["duration"] = round(c["end"] - c["start"], 2)
    sf.write(out / "wavs" / f"{c['id']}.wav", a24[int(c["start"] * sr24):int(c["end"] * sr24)], sr24, subtype="PCM_16")
    c["text"] = c["text"].replace("|", " ").replace("\n", " ").strip()

n_eval = max(1, len(clips) // 20)
eval_ids = {c["id"] for c in clips[len(clips) // 2::max(1, len(clips) // n_eval)][:n_eval]}
w = lambda name, lines: (out / name).write_text("\n".join(lines) + "\n", encoding="utf-8")
w("metadata.csv", [f"{c['id']}|{c['text']}|{c['text']}" for c in clips])
coqui = lambda keep: ["audio_file|text|speaker_name"] + [f"wavs/{c['id']}.wav|{c['text']}|skippy" for c in clips if keep(c)]
w("metadata_train.csv", coqui(lambda c: c["id"] not in eval_ids))
w("metadata_eval.csv", coqui(lambda c: c["id"] in eval_ids))
box = a.box_data.replace("\\", "/").rstrip("/")
w("metadata_f5.csv", ["audio_file|text"] + [f"{box}/wavs/{c['id']}.wav|{c['text']}" for c in clips])
summary = dict(clips=len(clips), minutes=round(sum(c["duration"] for c in clips) / 60, 1),
               from_manifest=sum(c["source"] == "manifest-ft" for c in clips), from_segments=sum(c["source"] == "segment" for c in clips),
               eval_clips=len(eval_ids), skipped_over_max=skipped,
               agreement=dict(clips=len(agreement), mean_wer=round(float(np.mean([x["wer"] for x in agreement])), 3) if agreement else None,
                              exact=sum(x["wer"] == 0 for x in agreement), worst=sorted(agreement, key=lambda x: -x["wer"])[:3]))
(out / "dataset.json").write_text(json.dumps(dict(summary=summary, clips=clips, agreement=agreement), indent=2), encoding="utf-8")
print(json.dumps({k: v for k, v in summary.items() if k != "agreement"}))
print(json.dumps(dict(agreement={k: v for k, v in summary["agreement"].items() if k != "worst"},
                      worst=[(x["clip"], x["wer"]) for x in summary["agreement"]["worst"]])))
