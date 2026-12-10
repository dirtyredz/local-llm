"""XTTS-v2 (coqui-tts) engine: zero-shot clone from a reference clip, upstream inference_stream."""
import glob
import logging
import os

import numpy as np
import torch
from TTS.tts.configs.xtts_config import XttsConfig
from TTS.tts.models.xtts import Xtts

REPO_DIR = "XTTS-v2"
log = logging.getLogger("tts")
CAP_FLOOR_S = 0.6  # added to the per-character cap: room for a one-word answer (about 1 s) but not for babble after it
FADE_S = 0.04  # fade-out when the cap truncates a stream
GEN_KEYS = ("temperature", "top_k", "top_p", "repetition_penalty", "length_penalty")  # sampling overrides a request may set
SILENCE_RMS = 0.012  # frame level (20 ms) counted as silence
END_SILENCE_S = 0.4  # this much silence, once the text should be spoken, ends the stream (stop token missed)
END_MIN_S_PER_CHAR, END_MIN_FLOOR_S = 0.055, 0.4  # earliest plausible end: 0.055 s/char + 0.4 s
ONE_WORD_CAP_S, ONE_WORD_GAP_S = 0.8, 0.1  # a one-word text: hard length cap, and the gap after the word that ends it
SHORT_WORDS = 3  # texts of up to this many words get the tighter cap below (2-3 word greetings babbled to the full cap)
SHORT_SILENCE_S, SHORT_MIN_S_PER_CHAR, SHORT_MIN_FLOOR_S = 0.25, 0.04, 0.3  # 2-3 word texts: end on this much silence once 0.04 s/char + 0.3 s have played


def short_text_cap(text):
    """Length cap (s) for a 2-3 word text: "Skippy here." (12 chars) -> 1.3 s, was 2.4 s."""
    return 0.7 + 0.05 * len(text)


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

    def stream(self, text, voice, gen=None):
        gpt_cond_latent, speaker_embedding = voice
        rate = self.sample_rate
        cap = CAP_FLOOR_S + self.max_sec_per_char * len(text) if self.max_sec_per_char > 0 else None
        min_end_s = END_MIN_S_PER_CHAR * len(text) + END_MIN_FLOOR_S  # the sentence cannot be over before this
        extra = {k: float(v) if k != "top_k" else int(v) for k, v in (gen or {}).items() if k in GEN_KEYS}
        short_end = False
        single = len(text.split()) == 1  # a one-word answer has no inner pause: the first gap after it is its end
        if single:
            one_cap = max(ONE_WORD_CAP_S, 0.5 + 0.06 * len(text))  # longer words get room
            cap = min(cap, one_cap) if cap is not None else one_cap
        elif cap is not None and len(text.split()) <= SHORT_WORDS:
            cap = min(cap, short_text_cap(text))  # very short lines babble on if given the per-char room
            short_end = True
        frame, sil_need = int(rate * 0.02), int((SHORT_SILENCE_S if short_end else END_SILENCE_S) * rate)
        if short_end:
            min_end_s = SHORT_MIN_S_PER_CHAR * len(text) + SHORT_MIN_FLOOR_S  # earlier end: babble starts about 0.3 s after the words
        gap_need = int(ONE_WORD_GAP_S * rate)
        started = False  # speech seen yet (leading silence does not count as a gap)
        carry = np.zeros(0, dtype=np.float32)  # tail samples of the last chunk that did not fill a frame
        emitted, quiet = 0, 0  # samples sent; trailing samples below the silence level (carried across chunks)
        with torch.inference_mode():
            for chunk in self.model.inference_stream(text, self.language, gpt_cond_latent, speaker_embedding,
                                                     stream_chunk_size=self.stream_chunk_size,
                                                     enable_text_splitting=True, **extra):
                audio = chunk.float().cpu().numpy().reshape(-1)
                # End-of-speech guard: after a long enough silence once the text should be spoken, the model has
                # missed its stop token and would babble on; the silence is dropped and the stream ends.
                buf = np.concatenate([carry, audio])  # frames span chunk edges; `base` = carried samples in buf
                base = len(carry)
                for k in range(0, len(buf) - frame + 1, frame):
                    is_quiet = float(np.sqrt(np.mean(buf[k:k + frame] ** 2))) < SILENCE_RMS
                    started = started or not is_quiet
                    quiet = quiet + frame if is_quiet else 0
                    if (single and started and quiet >= gap_need) or (
                            quiet >= sil_need and (emitted - base + k + frame) / rate >= min_end_s):
                        log.info("end-of-speech guard: %d chars, stopped after %.1f s (silence %.2f s)",
                                 len(text), (emitted - base + k + frame - quiet) / rate, quiet / rate)
                        end = max(k + frame - quiet - base, 0)
                        break
                else:
                    end = None
                carry = buf[len(buf) // frame * frame:]
                cap_keep = max(int(cap * rate) - emitted, 0) if cap is not None else None
                if cap_keep is not None and (end if end is not None else len(audio)) >= cap_keep:
                    audio = audio[:cap_keep].copy()  # cut at the cap, fading out: no click
                    n = min(int(rate * FADE_S), len(audio))
                    if n:
                        audio[-n:] *= np.linspace(1.0, 0.0, n, dtype=audio.dtype)
                    log.warning("runaway cap hit: %d chars, cap %.1f s; stream cut with a %d ms fade",
                                len(text), cap, int(FADE_S * 1000))
                    yield audio
                    return
                if end is not None:
                    yield audio[:end]
                    return
                yield audio
                emitted += len(audio)
