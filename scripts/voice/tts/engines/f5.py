"""F5-TTS v1 Base engine: zero-shot clone from a reference clip + transcript, upstream
infer_batch_process(streaming=True) with the socket server's short-first-chunk text split."""
import os
from importlib.resources import files

import soundfile
import torch
from hydra.utils import get_class
from omegaconf import OmegaConf
from f5_tts.infer.utils_infer import chunk_text, infer_batch_process, load_model, load_vocoder

MODEL = "F5TTS_v1_Base"
CKPT = os.path.join("F5-TTS", MODEL, "model_1250000.safetensors")
VOCAB = os.path.join("F5-TTS", MODEL, "vocab.txt")
VOCOS = "vocos-mel-24khz"


class Engine:
    sample_rate = 24000

    def __init__(self, model_root, nfe_step=32):
        cfg = OmegaConf.load(str(files("f5_tts").joinpath(f"configs/{MODEL}.yaml")))
        self.model = load_model(get_class(f"f5_tts.model.{cfg.model.backbone}"), cfg.model.arch,
                                ckpt_path=os.path.join(model_root, CKPT), mel_spec_type="vocos",
                                vocab_file=os.path.join(model_root, VOCAB), ode_method="euler",
                                use_ema=True, device="cuda")
        self.vocoder = load_vocoder("vocos", is_local=True, local_path=os.path.join(model_root, VOCOS), device="cuda")
        self.sample_rate = cfg.model.mel_spec.target_sample_rate
        self.nfe_step = nfe_step

    def prepare_voice(self, wav_path, transcript):
        if not transcript:
            raise ValueError(f"F5-TTS needs the reference transcript next to {wav_path} (ref.txt)")
        data, sr = soundfile.read(wav_path, dtype="float32", always_2d=True)
        audio = torch.from_numpy(data.T.copy())
        text = transcript if transcript.endswith(". ") else transcript.rstrip() + (" " if transcript.rstrip().endswith(".") else ". ")
        seconds = audio.shape[-1] / sr
        per_sec = len(text.encode("utf-8")) / seconds
        limits = [int(per_sec * (25 - seconds) / d) for d in (1, 2, 4)]  # max / few / min chars, as upstream
        return (audio, sr), text, limits

    def stream(self, text, voice, gen=None):
        ref, ref_text, (max_chars, few_chars, min_chars) = voice
        batches = chunk_text(text, max_chars=max_chars)
        batches = chunk_text(batches[0], max_chars=few_chars) + batches[1:]
        batches = chunk_text(batches[0], max_chars=min_chars) + batches[1:]
        for chunk, _sr in infer_batch_process(ref, ref_text, batches, self.model, self.vocoder, progress=None,
                                              nfe_step=self.nfe_step, device="cuda", streaming=True, chunk_size=2048):
            yield chunk
