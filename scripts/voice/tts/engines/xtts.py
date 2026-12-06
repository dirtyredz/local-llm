"""XTTS-v2 (coqui-tts) engine: zero-shot clone from a reference clip, upstream inference_stream."""
import glob
import logging
import os

import torch
from TTS.tts.configs.xtts_config import XttsConfig
from TTS.tts.models.xtts import Xtts

REPO_DIR = "XTTS-v2"
log = logging.getLogger("tts")
CAP_FLOOR_S = 1.5  # added to the per-character cap so short texts still get room


def resolve_checkpoint(path):
    """(weights .pth, its folder) for a .pth file or a training run folder (best_model.pth, else newest best_model*.pth)."""
    if os.path.isfile(path):
        return path, os.path.dirname(path)
    best = os.path.join(path, "best_model.pth")
    if os.path.isfile(best):
        return best, path
    found = sorted(glob.glob(os.path.join(path, "**", "best_model*.pth"), recursive=True)
                   or glob.glob(os.path.join(path, "**", "checkpoint_*.pth"), recursive=True), key=os.path.getmtime)
    if not found:
        raise SystemExit(f"no best_model*.pth or checkpoint_*.pth under {path}")
    return found[-1], os.path.dirname(found[-1])


class Engine:
    sample_rate = 24000

    def __init__(self, model_root, language="en", stream_chunk_size=20, checkpoint=None, max_sec_per_char=0.0):
        model_dir = os.path.join(model_root, REPO_DIR)
        weights, vocab, cfg = None, None, os.path.join(model_dir, "config.json")
        if checkpoint:  # a fine-tune run dir (or a .pth); config/vocab beside it win over the stock ones
            weights, run_dir = resolve_checkpoint(checkpoint)
            vocab = os.path.join(run_dir, "vocab.json")
            vocab = vocab if os.path.isfile(vocab) else None
            if os.path.isfile(os.path.join(run_dir, "config.json")):
                cfg = os.path.join(run_dir, "config.json")
        config = XttsConfig()
        config.load_json(cfg)
        self.model = Xtts.init_from_config(config)
        self.model.load_checkpoint(config, checkpoint_dir=model_dir, checkpoint_path=weights, vocab_path=vocab,
                                   use_deepspeed=False)
        self.model.cuda().eval()
        self.sample_rate = config.audio.output_sample_rate
        self.language, self.stream_chunk_size = language, stream_chunk_size
        self.max_sec_per_char = max_sec_per_char  # 0 = off; else runaway cap = CAP_FLOOR_S + this * len(text)

    def prepare_voice(self, wav_path, _transcript):
        with torch.inference_mode():
            return self.model.get_conditioning_latents(audio_path=[wav_path])

    def stream(self, text, voice):
        gpt_cond_latent, speaker_embedding = voice
        cap = CAP_FLOOR_S + self.max_sec_per_char * len(text) if self.max_sec_per_char > 0 else None
        emitted = 0
        with torch.inference_mode():
            for chunk in self.model.inference_stream(text, self.language, gpt_cond_latent, speaker_embedding,
                                                     stream_chunk_size=self.stream_chunk_size,
                                                     enable_text_splitting=True):
                audio = chunk.float().cpu().numpy().reshape(-1)
                yield audio
                emitted += len(audio)
                if cap is not None and emitted / self.sample_rate > cap:
                    log.warning("runaway cap hit: %d chars, %.1f s emitted > cap %.1f s; stream stopped",
                                len(text), emitted / self.sample_rate, cap)
                    return
