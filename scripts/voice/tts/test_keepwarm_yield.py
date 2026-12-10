"""Fast gate: keep-warm yields to a waiting request and logs slow synths. No GPU. Run: python test_keepwarm_yield.py"""
import asyncio
import logging
import os
import sys
import threading
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import server  # noqa: E402

CHUNK_S = 0.1


class FakeChunk:
    def clip(self, *_):
        return self

    def __mul__(self, _):
        return self

    def astype(self, _):
        return self

    def tobytes(self):
        return b"\0\0"


class FakeEngine:
    def __init__(self):
        self.chunks_done = 0

    def stream(self, text, voice, gen=None):
        for _ in range(30):
            time.sleep(CHUNK_S)
            self.chunks_done += 1
            yield FakeChunk()


class Capture(logging.Handler):
    def __init__(self):
        super().__init__()
        self.msgs = []

    def emit(self, record):
        self.msgs.append(record.getMessage())


cap = Capture()
server.log.addHandler(cap)
server.log.setLevel(logging.INFO)

svc = server.Service("fake", "", "")
svc.engine, svc.voices, svc.slow_warm_s = FakeEngine(), {"v": object()}, 0.05
svc.last_use = 0.0
threading.Thread(target=svc.keep_warm, args=(0.1, "hi", True), daemon=True).start()
while not svc.engine.chunks_done:
    time.sleep(0.01)  # keep-warm is now mid-synth

loop = asyncio.new_event_loop()
queue, cancel = asyncio.Queue(), threading.Event()
cancel.set()  # the request stops after its first chunk; we measure the lock wait
t0 = time.monotonic()
svc.produce("real", object(), queue, loop, cancel)
elapsed = time.monotonic() - t0
assert svc.engine.chunks_done < 10, f"keep-warm kept synthesising ({svc.engine.chunks_done} chunks)"
assert elapsed < 3 * CHUNK_S + 0.3, f"request waited {elapsed:.2f}s"
assert any("yielded" in m for m in cap.msgs), cap.msgs
assert svc.waiting == 0, svc.waiting
assert any("keep-warm synthesis took" in m for m in cap.msgs), cap.msgs
print("OK")
