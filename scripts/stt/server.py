"""Speech-to-text service: WhisperLive streaming websocket + OpenAI-compatible REST on one port.

Everything that transcribes is upstream WhisperLive / faster-whisper code. This file only:
  * loads one faster-whisper model on CUDA and shares it between the websocket clients
    (WhisperLive single-model mode) and the REST endpoint, so VRAM holds one copy;
  * serves WhisperLive's websocket protocol, its OpenAI-compatible REST app and a /health
    readiness probe on the same port (upstream runs them on two ports);
  * fixes the input format to 16 kHz mono PCM s16le and fills protocol defaults.

Routes:  ws://host:port/            WhisperLive protocol: first a JSON options text frame
                                     (may be {}), then binary PCM s16le frames, b"END_OF_AUDIO"
                                     to flush. Replies: {"segments": [{start,end,text,completed}]},
                                     completed=false is a revisable partial, true is final.
         POST /v1/audio/transcriptions   OpenAI-compatible (multipart file=16 kHz mono WAV)
         GET  /health                    200 when the model is loaded, 503 while loading
"""
import argparse
import asyncio
import glob
import json
import logging
import os
import sys
import sysconfig
import threading
import time
import uuid


def add_cuda_dll_dirs():
    """Make the pip-installed cuBLAS (nvidia-cublas-cu12) loadable by ctranslate2 on Windows."""
    site = sysconfig.get_paths()["purelib"]
    for d in glob.glob(os.path.join(site, "nvidia", "*", "bin")):
        os.add_dll_directory(d)
        os.environ["PATH"] = d + os.pathsep + os.environ.get("PATH", "")


add_cuda_dll_dirs()

import ctranslate2  # noqa: E402  (after the DLL directories are registered)


def check():
    count = ctranslate2.get_cuda_device_count()
    types = sorted(ctranslate2.get_supported_compute_types("cuda")) if count else []
    print(f"ctranslate2 {ctranslate2.__version__}: cuda devices={count} compute types={types}")
    return 0 if count and "float16" in types else 1


class BridgeSocket:
    """Gives WhisperLive's thread-based handler the sync websocket API it expects
    (recv/send/close), backed by a Starlette websocket on the event loop."""

    def __init__(self, ws, loop, defaults):
        self.ws, self.loop, self.defaults = ws, loop, defaults
        self.closed = False
        self.first = True

    def _run(self, coro):
        return asyncio.run_coroutine_threadsafe(coro, self.loop).result()

    def _gone(self):
        from websockets.exceptions import ConnectionClosed
        self.closed = True
        return ConnectionClosed(None, None)

    def recv(self):
        if self.closed:
            raise self._gone()
        try:
            msg = self._run(self.ws.receive())
        except Exception:
            raise self._gone()
        if msg["type"] == "websocket.disconnect":
            raise self._gone()
        data = msg.get("bytes") if msg.get("bytes") is not None else msg.get("text")
        if self.first and isinstance(data, str):
            self.first = False
            options = json.loads(data or "{}")
            for key, value in self.defaults.items():
                options.setdefault(key, value)
            options.setdefault("uid", str(uuid.uuid4()))
            return json.dumps(options)
        return data

    def send(self, data):
        if self.closed:
            raise self._gone()
        try:
            self._run(self.ws.send_text(data) if isinstance(data, str) else self.ws.send_bytes(data))
        except Exception:
            raise self._gone()

    def close(self):
        if not self.closed:
            self.closed = True
            try:
                self._run(self.ws.close())
            except Exception:
                pass


def build_app(args):
    from fastapi import FastAPI, WebSocket
    from fastapi.responses import JSONResponse
    from whisper_live.server import BackendType, ClientManager, TranscriptionServer
    from whisper_live.backend.faster_whisper_backend import ServeClientFasterWhisper
    from whisper_live.transcriber.transcriber_faster_whisper import WhisperModel
    import numpy as np

    name = os.path.basename(os.path.normpath(args.model_dir))
    state = {"ready": False, "error": None, "load_s": None}

    ts = TranscriptionServer()
    ts.cache_path = args.cache_dir
    ts.raw_pcm_input = True  # binary frames are PCM s16le unless the client says otherwise
    ts.default_model = args.model_dir
    ts.single_model = True
    ts.backend = BackendType.FASTER_WHISPER
    ts.client_manager = ClientManager(args.max_clients, args.max_connection_time)
    ts._resolve_rest_model = lambda requested: args.model_dir  # one resident model, whatever is asked
    defaults = {"use_vad": True, "language": args.language, "task": "transcribe", "model": args.model_dir,
                "same_output_threshold": args.same_output_threshold}

    def load():
        t0 = time.time()
        try:
            model = WhisperModel(args.model_dir, device="cuda", compute_type="float16", local_files_only=True)
            segments, _ = model.transcribe(np.zeros(16000, dtype=np.float32), language=args.language, beam_size=1)
            list(segments)  # warm the CUDA kernels once
            ServeClientFasterWhisper.SINGLE_MODEL = model
            ts.rest_models[args.model_dir] = model
            state["load_s"] = round(time.time() - t0, 1)
            state["ready"] = True
            logging.info(f"model {name} loaded on cuda float16 in {state['load_s']} s")
        except Exception as e:  # reported by /health
            state["error"] = str(e)
            logging.exception("model load failed")

    app = FastAPI(title="local-llm STT")

    @app.middleware("http")
    async def not_ready(request, call_next):
        if not state["ready"] and request.url.path != "/health":
            return JSONResponse({"status": "loading", "error": state["error"]}, status_code=503)
        return await call_next(request)

    @app.get("/health")
    async def health():
        if not state["ready"]:
            return JSONResponse({"status": "error" if state["error"] else "loading", "model": name,
                                 "error": state["error"]}, status_code=503)
        return {"status": "ok", "model": name, "device": "cuda", "compute_type": "float16",
                "load_s": state["load_s"], "clients": len(ts.client_manager.clients),
                "max_clients": ts.client_manager.max_clients}

    @app.websocket("/")
    async def stream(ws: WebSocket):
        await ws.accept()
        if not state["ready"]:
            await ws.send_text(json.dumps({"status": "WAIT", "message": "model loading"}))
            await ws.close(code=1013)
            return
        bridge = BridgeSocket(ws, asyncio.get_running_loop(), defaults)
        await asyncio.to_thread(ts.recv_audio, bridge, backend=BackendType.FASTER_WHISPER,
                                faster_whisper_custom_model_path=args.model_dir)

    app.mount("/", ts.build_rest_app("faster_whisper", faster_whisper_custom_model_path=args.model_dir))
    threading.Thread(target=load, daemon=True).start()
    return app


def main():
    p = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    p.add_argument("--check", action="store_true", help="only report whether CUDA float16 is usable")
    p.add_argument("--model-dir")
    p.add_argument("--host", default="0.0.0.0")
    p.add_argument("--port", type=int, default=8081)
    p.add_argument("--language", default="en", help="default when the client sends none")
    p.add_argument("--same-output-threshold", type=int, default=10,
                   help="WhisperLive: repeats of an unchanged partial before it is made final")
    p.add_argument("--max-clients", type=int, default=4)
    p.add_argument("--max-connection-time", type=int, default=86400)
    p.add_argument("--cache-dir", default=os.path.join(os.environ.get("TEMP", "."), "whisper-live"))
    args = p.parse_args()
    if args.check:
        return check()
    if not args.model_dir or not ctranslate2.contains_model(args.model_dir):
        print(f"not a CTranslate2 model directory: {args.model_dir}", file=sys.stderr)
        return 1
    logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(message)s")
    import uvicorn
    uvicorn.run(build_app(args), host=args.host, port=args.port, log_level="info", ws="websockets")
    return 0


if __name__ == "__main__":
    sys.exit(main())
