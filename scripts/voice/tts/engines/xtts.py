"""XTTS-v2 (coqui-tts) engine: zero-shot clone from a reference clip, upstream inference_stream."""
import os

import torch
from TTS.tts.configs.xtts_config import XttsConfig
from TTS.tts.models.xtts import Xtts

REPO_DIR = "XTTS-v2"


class Engine:
    sample_rate = 24000

    def __init__(self, model_root, language="en", stream_chunk_size=20):
        model_dir = os.path.join(model_root, REPO_DIR)
        config = XttsConfig()
        config.load_json(os.path.join(model_dir, "config.json"))
        self.model = Xtts.init_from_config(config)
        self.model.load_checkpoint(config, checkpoint_dir=model_dir, use_deepspeed=False)
        self.model.cuda().eval()
        self.sample_rate = config.audio.output_sample_rate
        self.language, self.stream_chunk_size = language, stream_chunk_size

    def prepare_voice(self, wav_path, _transcript):
        with torch.inference_mode():
            return self.model.get_conditioning_latents(audio_path=[wav_path])

    def stream(self, text, voice):
        gpt_cond_latent, speaker_embedding = voice
        with torch.inference_mode():
            for chunk in self.model.inference_stream(text, self.language, gpt_cond_latent, speaker_embedding,
                                                     stream_chunk_size=self.stream_chunk_size,
                                                     enable_text_splitting=True):
                yield chunk.float().cpu().numpy().reshape(-1)
