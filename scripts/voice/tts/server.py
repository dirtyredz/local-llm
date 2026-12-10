"""Text-to-speech service: OpenAI-style streaming speech on one port, one engine resident.

Synthesis is upstream engine code (engines/<name>.py wraps coqui-tts XTTS-v2 or F5-TTS streaming
inference). This file only loads one engine on CUDA, computes each voice's clone conditioning once,
warms the model, and streams the engine's audio chunks as raw PCM s16le mono.

Routes:  POST /v1/audio/speech   {"model": any, "input": text, "voice": clone id,
                                  "response_format": "pcm"} -> chunked raw PCM s16le mono at the
                                  engine's native rate (both engines: 24000), declared in the
                                  X-Sample-Rate header. A client disconnect stops synthesis.
         GET  /health            200 {engine, voices, sample_rate} when loaded and warm, 503 before
Keep-warm: after --keep-warm-s seconds without a request, one short phrase is synthesised (first
chunk only, discarded) so the next real request does not pay the idle penalty.
Voices:  <voices-dir>/<id>/ref.wav (mono reference clip) + ref.txt (its transcript; F5 needs it).
"""
import argparse
import asyncio
import importlib
import logging
import os
import sys
import threading
import time

log = logging.getLogger("tts")


def check():
    import torch

    ok = torch.cuda.is_available()
    name = torch.cuda.get_device_name(0) if ok else "-"
    print(f"torch {torch.__version__} cuda={torch.version.cuda} available={ok} device={name}")
    return 0 if ok else 1


def load_voices(engine, voices_dir):
    voices = {}
    for vid in sorted(os.listdir(voices_dir)):
        wav = os.path.join(voices_dir, vid, "ref.wav")
        if not os.path.isfile(wav):
            continue
        txt = os.path.join(voices_dir, vid, "ref.txt")
        text = open(txt, encoding="utf-8").read().strip() if os.path.isfile(txt) else ""
        voices[vid] = engine.prepare_voice(wav, text)
        log.info("voice %s ready (%s)", vid, wav)
    if not voices:
        raise SystemExit(f"no voices under {voices_dir} (expected <id>\\ref.wav)")
    return voices


class Service:
    def __init__(self, engine_name, model_dir, voices_dir, checkpoint=None, max_sec_per_char=0.0):
        self.engine_name, self.model_dir, self.voices_dir, self.checkpoint = engine_name, model_dir, voices_dir, checkpoint
        self.max_sec_per_char = max_sec_per_char
        self.engine = None
        self.voices = {}
        self.ready = False
        self.gpu = threading.Lock()  # one synthesis at a time on the single resident model
        self.last_use = time.monotonic()
        self.waiting = 0  # real requests queued for (or about to take) the GPU lock; keep-warm yields to them
        self._waiting_lock = threading.Lock()
        self.slow_warm_s = 2.0

    def _wait_delta(self, n):
        with self._waiting_lock:
            self.waiting += n

    def load(self):
        t0 = time.perf_counter()
        module = importlib.import_module(f"engines.{self.engine_name}")
        options = {**({"checkpoint": self.checkpoint} if self.checkpoint else {}),
                   **({"max_sec_per_char": self.max_sec_per_char} if self.max_sec_per_char > 0 else {})}
        self.engine = module.Engine(self.model_dir, **options)
        self.voices = load_voices(self.engine, self.voices_dir)
        first = next(iter(self.voices.values()))
        for _ in self.engine.stream("Warming up the voice model now.", first):
            pass
        self.ready = True
        log.info("ready: %s in %.1f s, voices %s", self.engine_name, time.perf_counter() - t0, list(self.voices))

    def keep_warm(self, every, text, full):
        """Background thread: when idle for `every` s, synthesise `text` (whole, or up to its first chunk)."""
        voice = next(iter(self.voices.values()))
        while True:
            time.sleep(min(1.0, every / 2))
            if time.monotonic() - self.last_use < every or not self.gpu.acquire(blocking=False):
                continue
            t0 = time.monotonic()
            try:
                for _ in self.engine.stream(text, voice):
                    if not full:
                        break
                    if self.waiting:
                        log.info("keep-warm yielded to a waiting request")
                        break
            except Exception as exc:
                log.warning("keep-warm synthesis failed: %s", exc)
            finally:
                took = time.monotonic() - t0
                if took > self.slow_warm_s:
                    log.warning("keep-warm synthesis took %.1f s", took)
                self.last_use = time.monotonic()
                self.gpu.release()

    def produce(self, text, voice, queue, loop, cancel, gen=None):
        """Worker thread: run the engine's streaming generator, hand PCM bytes to the event loop."""
        sent = 0
        t0 = self.last_use = time.monotonic()
        self._wait_delta(1)
        counted = True
        try:
            with self.gpu:
                self._wait_delta(-1)
                counted = False
                waited = time.monotonic() - t0
                for chunk in self.engine.stream(text, voice, gen):
                    if cancel.is_set():
                        log.info("client gone: synthesis stopped after %d chunks", sent)
                        break
                    pcm = (chunk.clip(-1.0, 1.0) * 32767.0).astype("<i2").tobytes()
                    loop.call_soon_threadsafe(queue.put_nowait, pcm)
                    if sent == 0:
                        log.info("first chunk %.0f ms after request (%.0f ms waiting for the GPU lock)",
                                 (time.monotonic() - t0) * 1000, waited * 1000)
                    sent += 1
        except Exception as exc:  # reported to the client as a truncated stream, logged here
            log.exception("synthesis failed: %s", exc)
        finally:
            if counted:
                self._wait_delta(-1)
            self.last_use = time.monotonic()
            loop.call_soon_threadsafe(queue.put_nowait, None)


def build_app(service):
    from starlette.applications import Starlette
    from starlette.responses import JSONResponse, StreamingResponse
    from starlette.routing import Route

    async def health(_request):
        if not service.ready:
            return JSONResponse({"status": "loading", "engine": service.engine_name}, status_code=503)
        return JSONResponse({"status": "ok", "engine": service.engine_name, "voices": list(service.voices),
                             "sample_rate": service.engine.sample_rate,
                             "max_sec_per_char": getattr(service.engine, "max_sec_per_char", 0.0)})

    async def speech(request):
        if not service.ready:
            return JSONResponse({"error": "loading"}, status_code=503)
        body = await request.json()
        text = (body.get("input") or "").strip()
        fmt = body.get("response_format", "pcm")
        voice = service.voices.get(body.get("voice") or "")
        if not text:
            return JSONResponse({"error": "input is empty"}, status_code=400)
        if fmt != "pcm":
            return JSONResponse({"error": "only response_format=pcm is supported"}, status_code=400)
        if voice is None:
            return JSONResponse({"error": f"unknown voice; have {list(service.voices)}"}, status_code=400)

        loop = asyncio.get_running_loop()
        queue, cancel = asyncio.Queue(), threading.Event()
        threading.Thread(target=service.produce, args=(text, voice, queue, loop, cancel, body.get("gen")), daemon=True).start()

        async def body_iter():
            try:
                while (pcm := await queue.get()) is not None:
                    yield pcm
            finally:
                cancel.set()  # client disconnected (Starlette cancels this generator) or stream ended

        rate = str(service.engine.sample_rate)
        return StreamingResponse(body_iter(), media_type="audio/pcm",
                                 headers={"X-Sample-Rate": rate, "X-Channels": "1", "X-Sample-Format": "s16le"})

    return Starlette(routes=[Route("/health", health), Route("/v1/audio/speech", speech, methods=["POST"])])


def main():
    p = argparse.ArgumentParser()
    p.add_argument("--check", action="store_true", help="report torch/CUDA and exit (0 if CUDA usable)")
    p.add_argument("--engine", choices=["xtts", "f5"])
    p.add_argument("--model-dir", help="engine model root (tts\\models)")
    p.add_argument("--voices-dir")
    p.add_argument("--max-sec-per-char", type=float, default=0.0,
                   help="xtts only: stop a stream longer than 0.6 s + this x len(text) seconds, faded out (runaway cap; 0 = off; one-word texts also have their own cap)")
    p.add_argument("--checkpoint", help="xtts only: fine-tune run folder or .pth to load instead of the stock weights")
    p.add_argument("--host", default="0.0.0.0")
    p.add_argument("--port", type=int, default=8082)
    p.add_argument("--keep-warm-s", type=float, default=15.0, help="idle seconds between keep-warm syntheses (0 = off)")
    p.add_argument("--keep-warm-text", default="Okay.", help="phrase the keep-warm synthesises")
    p.add_argument("--keep-warm-full", action="store_true", help="synthesise the whole phrase, not only its first chunk")
    a = p.parse_args()
    if a.check:
        return check()
    logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(name)s: %(message)s")
    sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))  # engines/ (python -I drops the script dir)

    import uvicorn

    service = Service(a.engine, a.model_dir, a.voices_dir, a.checkpoint, a.max_sec_per_char)
    def load_or_exit():
        try:
            service.load()
        except BaseException:
            log.exception("load failed")
            os._exit(2)
        if a.keep_warm_s > 0:
            threading.Thread(target=service.keep_warm, args=(a.keep_warm_s, a.keep_warm_text, a.keep_warm_full), daemon=True, name="keep-warm").start()

    threading.Thread(target=load_or_exit, daemon=True, name="load").start()
    uvicorn.run(build_app(service), host=a.host, port=a.port, log_level="info")
    return 0


if __name__ == "__main__":
    sys.exit(main())
