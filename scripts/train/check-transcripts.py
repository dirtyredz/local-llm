r"""Dataset transcript spot-check without listening: a second, different faster-whisper model re-transcribes every clip.

usage: <stt venv python> check-transcripts.py --data C:\local-llm\train\data\skippy --model C:\local-llm\stt\models\<other model>
           [--threshold 0.15] [--script reference.txt] [--out <dir>] [--device cuda|cpu]
The STT service's own model made the transcripts, so use a DIFFERENT model dir (large-v3 non-turbo, medium.en, ...;
local dir, or a model name if the HF cache has it). Text is lowercased and stripped of punctuation before comparing.
Writes <out>\transcript-check.csv (every clip), <out>\mismatches.csv (WER > --threshold) and prints overall stats.
--script: optional text file of the lines the owner read; each metadata text is reported with its closest script
line (word-level similarity) so a wrong transcript shows up as a diff against what was meant to be said.
Needs only faster-whisper (the STT venv). The service holds ~2.4 GB VRAM; use --device cpu if the GPU is busy.
"""
import argparse
import csv
import difflib
import glob
import os
import re
import sysconfig


def words(t):
    return re.sub(r"[^a-z0-9' ]+", " ", t.lower().replace("-", " ")).split()


def wer(ref, hyp):
    r, h = words(ref), words(hyp)
    d = list(range(len(h) + 1))
    for i in range(1, len(r) + 1):
        prev, d[0] = d[0], i
        for j in range(1, len(h) + 1):
            prev, d[j] = d[j], min(d[j] + 1, d[j - 1] + 1, prev + (r[i - 1] != h[j - 1]))
    return d[len(h)] / max(1, len(r))


def read_rows(data):
    rows = {}
    for name in ("metadata_train.full.csv", "metadata_train.csv", "metadata_eval.csv"):
        path = os.path.join(data, name)
        if not os.path.isfile(path):
            continue
        for line in open(path, encoding="utf-8").read().splitlines()[1:]:
            parts = line.split("|")
            if len(parts) >= 2 and parts[0] not in rows:
                rows[parts[0]] = parts[1]
    return rows


def best_script_line(text, script):
    m = max(script, key=lambda s: difflib.SequenceMatcher(None, words(text), words(s)).ratio())
    return m, round(1 - difflib.SequenceMatcher(None, words(text), words(m)).ratio(), 3)


def main():
    p = argparse.ArgumentParser()
    p.add_argument("--data", required=True)
    p.add_argument("--model", required=True)
    p.add_argument("--threshold", type=float, default=0.15)
    p.add_argument("--script")
    p.add_argument("--out")
    p.add_argument("--device", default="cuda")
    p.add_argument("--language", default="en")
    a = p.parse_args()
    out = a.out or a.data
    os.makedirs(out, exist_ok=True)
    for d in glob.glob(os.path.join(sysconfig.get_paths()["purelib"], "nvidia", "*", "bin")):  # pip cuBLAS, as stt\server.py
        os.add_dll_directory(d)
        os.environ["PATH"] = d + os.pathsep + os.environ.get("PATH", "")
    from faster_whisper import WhisperModel

    model = WhisperModel(a.model, device=a.device, compute_type="float16" if a.device == "cuda" else "int8")
    script = [l.strip() for l in open(a.script, encoding="utf-8") if l.strip()] if a.script and os.path.isfile(a.script) else []
    results = []
    for wav, text in read_rows(a.data).items():
        segs, _ = model.transcribe(os.path.join(a.data, wav), language=a.language, beam_size=5, vad_filter=False)
        heard = " ".join(s.text.strip() for s in segs).strip()
        row = {"clip": wav, "wer": round(wer(text, heard), 3), "metadata": text, "second_pass": heard}
        if script:
            row["script_line"], row["script_diff"] = best_script_line(text, script)
        results.append(row)
        print(f"{row['wer']:.3f}  {wav}", flush=True)
    cols = list(results[0]) if results else ["clip", "wer", "metadata", "second_pass"]
    for name, sel in (("transcript-check.csv", results), ("mismatches.csv", [r for r in results if r["wer"] > a.threshold])):
        with open(os.path.join(out, name), "w", encoding="utf-8", newline="") as fh:
            w = csv.DictWriter(fh, fieldnames=cols)
            w.writeheader()
            w.writerows(sorted(sel, key=lambda r: -r["wer"]))
    bad = [r for r in results if r["wer"] > a.threshold]
    mean = sum(r["wer"] for r in results) / max(1, len(results))
    print(f"clips {len(results)}  mean WER {mean:.3f}  exact {sum(r['wer'] == 0 for r in results)}  "
          f"above {a.threshold}: {len(bad)}  -> {os.path.join(out, 'mismatches.csv')}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
