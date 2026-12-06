// STT probe, run on a LAN client (Node 22+, ffmpeg on PATH). Takes a slice of an input file,
// streams it over the websocket at real-time pace as 16 kHz mono PCM s16le (100 ms frames), then
// keeps the line open with silence (as an idle mic would) until the utterance is final, and also
// sends the same slice as a WAV to POST /v1/audio/transcriptions.
//
//   node probe.mjs --audio "<file>" --start 63.2 --dur 7.5 [--url http://192.0.2.10:8081]
//                  [--tail 6] [--same-output-threshold N] [--no-rest] [--no-ws]
//
// Prints each partial/final with its time since the first frame, then one JSON summary line:
// first partial after stream start, final latency after the last speech frame was sent (silence
// mode, and END_OF_AUDIO flush mode when --flush), REST wall time and real-time factor.
import { spawnSync } from 'node:child_process';

const args = Object.fromEntries(process.argv.slice(2).reduce((acc, a, i, all) => {
  if (a.startsWith('--')) acc.push([a.slice(2), all[i + 1] && !all[i + 1].startsWith('--') ? all[i + 1] : true]);
  return acc;
}, []));
const base = (args.url || 'http://192.0.2.10:8081').replace(/\/$/, '');
const start = Number(args.start || 0), dur = Number(args.dur || 10), tail = Number(args.tail || 6);
if (!args.audio) { console.error('usage: node probe.mjs --audio <file> --start <s> --dur <s>'); process.exit(1); }

function decode(format) {
  const r = spawnSync('ffmpeg', ['-v', 'error', '-ss', String(start), '-t', String(dur), '-i', args.audio,
    '-ac', '1', '-ar', '16000', '-f', format, ...(format === 'wav' ? ['-acodec', 'pcm_s16le'] : []), '-'],
  { maxBuffer: 1 << 30 });
  if (r.status !== 0) throw new Error(`ffmpeg failed: ${r.stderr}`);
  return r.stdout;
}

const sleep = (ms) => new Promise((res) => setTimeout(res, ms));

async function streamWs(flush) {
  const pcm = decode('s16le');
  const ws = new WebSocket(base.replace(/^http/, 'ws') + '/');
  ws.binaryType = 'arraybuffer';
  const out = { partials: 0, firstPartialS: null, finalLatencyS: null, text: '' };
  let t0 = 0, speechEndAt = 0, done = false, ready;
  const readyP = new Promise((res) => { ready = res; });
  ws.onmessage = (ev) => {
    const m = JSON.parse(ev.data);
    if (m.message === 'SERVER_READY') return ready();
    if (m.status) { console.log('server:', JSON.stringify(m)); return; }
    if (!m.segments) return;
    const now = performance.now();
    const t = ((now - t0) / 1000).toFixed(2);
    const last = m.segments[m.segments.length - 1];
    const allFinal = m.segments.every((s) => s.completed);
    if (!allFinal) { out.partials++; if (out.firstPartialS === null) out.firstPartialS = +t; }
    console.log(`${t}s ${allFinal ? 'FINAL  ' : 'partial'} ${last.text.trim()}`);
    if (allFinal && speechEndAt && out.finalLatencyS === null) {
      out.finalLatencyS = +((now - speechEndAt) / 1000).toFixed(3);
      out.text = m.segments.map((s) => s.text.trim()).join(' ');
      done = true;
    }
  };
  await new Promise((res, rej) => { ws.onopen = res; ws.onerror = rej; });
  const opts = { uid: `probe-${Date.now()}` };
  if (args['same-output-threshold']) opts.same_output_threshold = Number(args['same-output-threshold']);
  ws.send(JSON.stringify(opts));
  await readyP;
  const frame = 3200; // 100 ms of 16 kHz s16le
  t0 = performance.now();
  for (let off = 0, i = 0; off < pcm.length; off += frame, i++) {
    ws.send(pcm.subarray(off, off + frame));
    const wait = t0 + (i + 1) * 100 - performance.now();
    if (wait > 0) await sleep(wait);
  }
  speechEndAt = performance.now();
  if (flush) ws.send(Buffer.from('END_OF_AUDIO'));
  else {
    const silence = Buffer.alloc(frame);
    for (let i = 0; i < tail * 10 && !done; i++) { ws.send(silence); await sleep(100); }
  }
  const until = performance.now() + 5000;
  while (!done && performance.now() < until) await sleep(20);
  ws.close();
  return out;
}

async function rest() {
  const wav = decode('wav');
  const form = new FormData();
  form.append('file', new Blob([wav], { type: 'audio/wav' }), 'probe.wav');
  form.append('model', 'whisper-1');
  form.append('language', 'en');
  const t = performance.now();
  const r = await fetch(`${base}/v1/audio/transcriptions`, { method: 'POST', body: form });
  const wallS = (performance.now() - t) / 1000;
  const body = await r.json();
  return { status: r.status, wallS: +wallS.toFixed(3), rtf: +(wallS / dur).toFixed(4), text: (body.text || JSON.stringify(body)).trim() };
}

const health = await fetch(`${base}/health`).then(async (r) => ({ status: r.status, body: await r.json() }));
console.log('health:', JSON.stringify(health));
const summary = { audio: args.audio.split(/[\\/]/).pop(), start, dur, health: health.status };
if (!args['no-ws']) summary.ws = await streamWs(false);
if (args.flush) summary.wsFlush = await streamWs(true);
if (!args['no-rest']) summary.rest = await rest();
console.log('SUMMARY ' + JSON.stringify(summary));
