"""Voice-like request latency while background requests run (stdlib only; runs ON the box).

Usage: python slots_bench.py <port> <label> <out.jsonl>
Scenarios: solo voice TTFT; voice TTFT with 1 and 3 background coding-like requests looping;
TTFT vs prompt size (cache off). Each voice request is a streamed chat with a ~700-token persona
system prompt + 8 history turns, max_tokens 60, like the hybrid brain.
"""
import http.client, json, sys, threading, time, statistics

PORT, LABEL, OUT = int(sys.argv[1]), sys.argv[2], sys.argv[3]
PERSONA = ("You are Skippy, a sardonic, brilliant AI voice assistant. Keep spoken replies short, plain text, in character. "
           "Never answer questions about current state from memory. ") * 18
HIST = []
for i in range(8):
    HIST += [{"role": "user", "content": f"Tell me a quick thing number {i} about boats."},
             {"role": "assistant", "content": "Boats float because they displace water; that is the whole trick, monkey."}]
CODE = ("function Example-$i { param([string]$Name) $items = Get-ChildItem -Path C:\\local-llm -Recurse | Where-Object { $_.Name -like $Name }; "
        "foreach ($it in $items) { Write-Host $it.FullName } }\n") * 40


def stream(messages, max_tokens, cache=True):
    body = json.dumps({"model": "qwen4-35b-a3b", "messages": messages, "max_tokens": max_tokens, "stream": True,
                       "cache_prompt": cache})
    c = http.client.HTTPConnection("127.0.0.1", PORT, timeout=300)
    t0 = time.perf_counter(); first = None; n = 0
    c.request("POST", "/v1/chat/completions", body, {"Content-Type": "application/json"})
    r = c.getresponse()
    for line in r:
        if not line.startswith(b"data: ") or line.strip() == b"data: [DONE]":
            continue
        d = json.loads(line[6:])
        ch = d.get("choices") or []
        if ch and ch[0].get("delta", {}).get("content"):
            n += 1
            if first is None:
                first = time.perf_counter() - t0
    c.close()
    return first or 0.0, time.perf_counter() - t0, n


def voice(i):
    m = [{"role": "system", "content": PERSONA}] + HIST + [{"role": "user", "content": f"Say something short about the number {i}."}]
    return stream(m, 60)


def bg(i):
    return stream([{"role": "user", "content": CODE.replace("$i", str(i)) + "\nExplain what this does in detail."}], 300, cache=False)


def pct(v, p):
    v = sorted(v)
    return v[min(len(v) - 1, int(round(p / 100 * (len(v) - 1))))]


def tps(x):
    return x[2] / max(x[1] - x[0], 1e-6)


def emit(row):
    row["label"] = LABEL
    print(json.dumps(row), flush=True)
    open(OUT, "a").write(json.dumps(row) + "\n")


voice(0)
bg(0)  # warm
solo = [voice(i + 1) for i in range(6)]
emit({"scenario": "solo", "ttft_s": [round(x[0], 3) for x in solo], "p50": round(statistics.median(x[0] for x in solo), 3),
      "tps": round(statistics.median(tps(x) for x in solo), 1)})
s = bg(1)
emit({"scenario": "bg-solo", "ttft_s": round(s[0], 3), "total_s": round(s[1], 2), "chunks": s[2], "tps": round(tps(s), 1)})

for k in (1, 3):
    stop = threading.Event()
    stats = []

    def loop(j):
        while not stop.is_set():
            try:
                stats.append(bg(j))
            except Exception:
                pass

    th = [threading.Thread(target=loop, args=(j,)) for j in range(k)]
    for t in th:
        t.start()
    time.sleep(2)
    v = []
    for i in range(8):
        v.append(voice(100 + i))
        time.sleep(0.5)
    stop.set()
    for t in th:
        t.join()
    ttft = [x[0] for x in v]
    emit({"scenario": f"voice+{k}bg", "ttft_s": [round(x, 2) for x in ttft], "p50": round(pct(ttft, 50), 2), "p95": round(pct(ttft, 95), 2),
          "voice_tps_med": round(statistics.median(tps(x) for x in v), 1),
          "bg_done": len(stats), "bg_tps_med": round(statistics.median(tps(x) for x in stats), 1) if stats else None})

if LABEL.startswith("np1"):  # TTFT vs prompt size, cache off
    rows = []
    for reps in (1, 4, 12, 25):
        txt = ("The quick brown fox jumps over the lazy dog near the quiet river bank. " * 8 + "\n") * reps  # ~160 tok each
        m = [{"role": "system", "content": PERSONA}, {"role": "user", "content": txt + "\nSay hi."}]
        r = stream(m, 20, cache=False)
        rows.append({"approx_prompt_tok": 700 + 160 * reps, "ttft_s": round(r[0], 3)})
    emit({"scenario": "ttft-vs-prompt", "rows": rows})
