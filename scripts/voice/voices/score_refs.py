"""Score skippy voice-reference candidates (runs on the box with the XTTS venv, CPU only).

Fingerprint = XTTS-v2's own speaker encoder (H/ASP, the `speaker_embedding` returned by
get_conditioning_latents), the same method as the S1c clone check. For every clip in --clips
(the skippy comparison set: ref_*, ft_*, temp) it computes the embedding once, then reports:
  clips[<name>].set_sim   mean cosine vs every OTHER clip (single-speaker consistency of the clip)
  clips[<name>].floor_db  5th-percentile 20 ms frame level = the pauses between words (a music bed keeps it high)
  outputs[<file>].set_sim mean cosine of a TTS output vs the whole set minus the candidate's own clip
Output file names are <candidate>-s<sentence>-r<run>.wav (scripts/voice/tts/probe.mjs --tag <candidate>).
  python -I score_refs.py --model-dir C:\\local-llm\\tts\\models\\XTTS-v2 --clips <dir> --outputs <dir> --json <file>
"""
import argparse
import glob
import json
import os
import wave

import numpy as np
import torch
from TTS.tts.configs.xtts_config import XttsConfig
from TTS.tts.models.xtts import Xtts


def floor_db(path):
    with wave.open(path) as w:
        x = np.frombuffer(w.readframes(w.getnframes()), dtype="<i2").astype(np.float32) / 32768.0
        n = int(w.getframerate() * 0.02)
    frames = x[: len(x) // n * n].reshape(-1, n)
    db = 20 * np.log10(np.sqrt((frames ** 2).mean(axis=1)) + 1e-9)
    return float(np.percentile(db, 5))


def main():
    p = argparse.ArgumentParser()
    p.add_argument("--model-dir", required=True)
    p.add_argument("--clips", required=True)
    p.add_argument("--outputs", required=True)
    p.add_argument("--json", required=True)
    a = p.parse_args()
    c = XttsConfig()
    c.load_json(os.path.join(a.model_dir, "config.json"))
    m = Xtts.init_from_config(c)
    m.load_checkpoint(c, checkpoint_dir=a.model_dir, use_deepspeed=False)
    m.eval()

    def emb(path):
        with torch.inference_mode():
            return torch.nn.functional.normalize(m.get_conditioning_latents(audio_path=[path])[1].flatten(), dim=0)

    clips = {os.path.splitext(os.path.basename(f))[0]: f for f in sorted(glob.glob(os.path.join(a.clips, "*.wav")))}
    E = {k: emb(f) for k, f in clips.items()}

    def set_sim(e, exclude):
        return float(np.mean([float(e @ v) for k, v in E.items() if k != exclude]))

    out = {"method": "XTTS-v2 speaker encoder cosine, mean vs comparison set minus own clip", "clips": {}, "outputs": {}}
    for k, f in clips.items():
        out["clips"][k] = {"set_sim": round(set_sim(E[k], k), 4), "floor_db": round(floor_db(f), 1)}
    for f in sorted(glob.glob(os.path.join(a.outputs, "*.wav"))):
        if f.endswith(".16k.wav"):  # probe.mjs's STT copies
            continue
        name = os.path.basename(f)
        cand = name.rsplit("-s", 1)[0]
        with wave.open(f) as w:
            dur = w.getnframes() / w.getframerate()
        out["outputs"][name] = {"candidate": cand, "audio_s": round(dur, 2), "set_sim": round(set_sim(emb(f), cand), 4)}
        print(name, out["outputs"][name], flush=True)
    with open(a.json, "w", encoding="utf-8") as fh:
        json.dump(out, fh, indent=1)


if __name__ == "__main__":
    main()
