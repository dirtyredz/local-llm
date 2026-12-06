r"""Hold clips out of XTTS training BEFORE the run (stdlib only; any python).

usage: python split-heldout.py <data dir> [--count 8] [--seed 6] [--min-words 6]
Moves --count clips (deterministic for the seed, at least --min-words words each) from metadata_train.csv
into <data dir>\heldout.txt (lines: id|text|wav path relative to the data dir). The untouched train CSV is
kept once as metadata_train.full.csv. Does nothing if heldout.txt already exists (idempotent).
"""
import argparse
import os
import random
import shutil


def main():
    p = argparse.ArgumentParser()
    p.add_argument("data")
    p.add_argument("--count", type=int, default=8)
    p.add_argument("--seed", type=int, default=6)
    p.add_argument("--min-words", type=int, default=6)
    a = p.parse_args()
    held, train = os.path.join(a.data, "heldout.txt"), os.path.join(a.data, "metadata_train.csv")
    if os.path.isfile(held):
        print(f"heldout.txt exists ({sum(1 for _ in open(held, encoding='utf-8'))} clips): nothing to do")
        return 0
    lines = open(train, encoding="utf-8").read().splitlines()
    header, rows = lines[0], [r.split("|") for r in lines[1:] if r.strip()]
    ok = sorted((i for i, r in enumerate(rows) if len(r[1].split()) >= a.min_words))
    if len(ok) < a.count:
        raise SystemExit(f"only {len(ok)} clips with >= {a.min_words} words in {train}")
    pick = set(random.Random(a.seed).sample(ok, a.count))
    full = os.path.join(a.data, "metadata_train.full.csv")
    if not os.path.isfile(full):
        shutil.copy2(train, full)
    open(held, "w", encoding="utf-8", newline="\n").write(
        "".join(f"{os.path.splitext(os.path.basename(rows[i][0]))[0]}|{rows[i][1]}|{rows[i][0]}\n" for i in sorted(pick)))
    keep = [header] + ["|".join(r) for i, r in enumerate(rows) if i not in pick]
    open(train, "w", encoding="utf-8", newline="\n").write("\n".join(keep) + "\n")
    print(f"held out {len(pick)} clips -> {held}; {len(rows) - len(pick)} remain in metadata_train.csv")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
