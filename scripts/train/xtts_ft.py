"""XTTS-v2 GPT fine-tune: the Coqui (idiap coqui-tts 0.28.0) xtts_ft_demo recipe, run from the command line.

usage: python xtts_ft.py --check
       python xtts_ft.py --data <dir with metadata_train.csv/metadata_eval.csv> --base <XTTS-v2 dir> --out <dir>
                         [--epochs 6] [--batch 2] [--grad-accum 126] [--max-audio-seconds 15] [--save-each-epoch]
The recipe downloads the base model into <out>/run/training/XTTS_v2.0_original_model_files unless the
files are already there; we copy them from --base so nothing is fetched. CSVs: header audio_file|text|speaker_name,
audio_file relative to --data. --save-each-epoch keeps a Trainer checkpoint_<step>.pth after every epoch and prints
"[epoch-done] <n> <step> <seconds since start>" (run-xtts-ft.ps1 reads those). Prints one JSON line: output folder, seconds, peak VRAM.
"""
import argparse, json, os, shutil, sys, time

BASE_FILES = ("config.json", "dvae.pth", "mel_stats.pth", "model.pth", "vocab.json")


def force_single_process_loaders():
    """The recipe hard-codes DataLoader workers in train_gpt; on Windows they respawn endlessly after an epoch
    (the 2026-12-06 hang). Wrap the config class it uses so both loaders run in-process (workers 0)."""
    import TTS.demos.xtts_ft_demo.utils.gpt_train as recipe
    original = getattr(recipe, "GPTTrainerConfig", None)
    if original is None:
        print("[loader-workers] GPTTrainerConfig not found in the recipe: workers NOT forced to 0", flush=True)
        return

    def config(*args, **kwargs):
        kwargs.update(num_loader_workers=0, num_eval_loader_workers=0)
        return original(*args, **kwargs)

    recipe.GPTTrainerConfig = config


def patch_epoch_checkpoints(t0):
    """Wrap Trainer.train_epoch: after each epoch keep a checkpoint (pruning off) and print a timing line."""
    from trainer import Trainer
    original, done = Trainer.train_epoch, [0]

    def train_epoch(self, *args, **kwargs):
        result = original(self, *args, **kwargs)
        done[0] += 1
        step = getattr(self, "total_steps_done", -1)
        try:
            self.config.save_n_checkpoints = 999
            self.save_checkpoint()
        except Exception as exc:  # a checkpoint problem must not kill the run
            print(f"[epoch-checkpoint-failed] {exc}", flush=True)
        print(f"[epoch-done] {done[0]} {step} {time.time() - t0:.1f}", flush=True)
        return result

    Trainer.train_epoch = train_epoch


def main():
    p = argparse.ArgumentParser()
    p.add_argument("--check", action="store_true")
    p.add_argument("--data"); p.add_argument("--base"); p.add_argument("--out")
    p.add_argument("--epochs", type=int, default=6)
    p.add_argument("--batch", type=int, default=2)
    p.add_argument("--grad-accum", type=int, default=126)
    p.add_argument("--max-audio-seconds", type=float, default=15.0)
    p.add_argument("--language", default="en")
    p.add_argument("--save-each-epoch", action="store_true")
    p.add_argument("--train-csv", default="metadata_train.csv"); p.add_argument("--eval-csv", default="metadata_eval.csv")
    a = p.parse_args()

    import torch
    from trainer import Trainer  # noqa: F401
    from TTS.demos.xtts_ft_demo.utils.gpt_train import train_gpt
    if a.check:
        from importlib.metadata import version
        print(json.dumps(dict(coqui_tts=version("coqui-tts"), trainer=version("coqui-tts-trainer"), torch=torch.__version__,
                              cuda=torch.version.cuda, gpu=torch.cuda.get_device_name(0))))
        sys.exit(0 if torch.cuda.is_available() else 1)

    files_dir = os.path.join(a.out, "run", "training", "XTTS_v2.0_original_model_files")
    os.makedirs(files_dir, exist_ok=True)
    for f in BASE_FILES:
        if not os.path.isfile(os.path.join(files_dir, f)): shutil.copy2(os.path.join(a.base, f), files_dir)
    force_single_process_loaders()
    t0 = time.time()
    if a.save_each_epoch:
        patch_epoch_checkpoints(t0)
    torch.cuda.reset_peak_memory_stats()
    _, _, _, trainer_out, speaker_ref = train_gpt(
        a.language, a.epochs, a.batch, a.grad_accum,
        os.path.join(a.data, a.train_csv), os.path.join(a.data, a.eval_csv),
        a.out, max_audio_length=int(a.max_audio_seconds * 22050))
    print(json.dumps(dict(output=trainer_out, speaker_ref=speaker_ref, seconds=round(time.time() - t0, 1),
                          peak_vram_gib=round(torch.cuda.max_memory_reserved() / 2**30, 2)), default=str))


if __name__ == "__main__":  # the recipe's DataLoader workers re-import this module on Windows (spawn)
    main()
