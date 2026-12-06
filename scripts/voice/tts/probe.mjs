// TTS probe (devpc, Node 22 + ffmpeg): stream speech from the box, time it, check it with STT.
// For each sentence x run: POST /v1/audio/speech, time request -> first PCM chunk and -> end,
// save the PCM as a WAV, then (with --stt) resample to 16 kHz with ffmpeg, transcribe it on the STT
// service and report the word error rate against the input text (intelligibility check).
//   node scripts/voice/tts/probe.mjs --out .tmp/tts-probe [--url http://192.0.2.10:8082] [--voice skippy]
//        [--runs 3] [--stt http://192.0.2.10:8081] [--text "..."]... [--cancel-after-first]
//        [--gaps 20,60,300]   (idle-penalty mode: wait each gap, then time one sentence)
import { spawnSync } from 'node:child_process';
import { mkdirSync, readFileSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';
import { parseArgs } from 'node:util';

const { values: a } = parseArgs({
  options: {
    url: { type: 'string', default: 'http://192.0.2.10:8082' },
    voice: { type: 'string', default: 'skippy' },
    runs: { type: 'string', default: '3' },
    stt: { type: 'string' },
    out: { type: 'string', default: '.tmp/tts-probe' },
    text: { type: 'string', multiple: true },
    tag: { type: 'string', default: 'run' },
    gaps: { type: 'string' },
    'cancel-after-first': { type: 'boolean', default: false },
  },
});
const sentences = a.text ?? [
  'Hey there, monkey.',
  'Look, I already told you the reactor is fine, so stop poking at the controls.',
  'I am Skippy, and frankly it is exhausting being this awesome while surrounded by filthy monkeys who cannot even count past ten without taking their shoes off.',
];
mkdirSync(a.out, { recursive: true });

function wav(pcm, rate) {
  const h = Buffer.alloc(44);
  h.write('RIFF', 0); h.writeUInt32LE(36 + pcm.length, 4); h.write('WAVE', 8); h.write('fmt ', 12);
  h.writeUInt32LE(16, 16); h.writeUInt16LE(1, 20); h.writeUInt16LE(1, 22); h.writeUInt32LE(rate, 24);
  h.writeUInt32LE(rate * 2, 28); h.writeUInt16LE(2, 32); h.writeUInt16LE(16, 34); h.write('data', 36); h.writeUInt32LE(pcm.length, 40);
  return Buffer.concat([h, pcm]);
}

const words = (s) => s.toLowerCase().replace(/[^a-z0-9' ]+/g, ' ').split(/\s+/).filter(Boolean);
function wer(ref, hyp) {
  const r = words(ref), h = words(hyp);
  let prev = Array.from({ length: h.length + 1 }, (_, j) => j);
  for (let i = 1; i <= r.length; i++) {
    const cur = [i];
    for (let j = 1; j <= h.length; j++) cur[j] = Math.min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + (r[i - 1] === h[j - 1] ? 0 : 1));
    prev = cur;
  }
  return prev[h.length] / Math.max(1, r.length);
}

async function transcribe(file) {
  const f16 = file.replace(/\.wav$/, '.16k.wav');
  const ff = spawnSync('ffmpeg', ['-hide_banner', '-loglevel', 'error', '-y', '-i', file, '-ac', '1', '-ar', '16000', f16]);
  if (ff.status !== 0) throw new Error(`ffmpeg failed: ${ff.stderr}`);
  const form = new FormData();
  form.append('model', 'whisper');
  form.append('file', new Blob([readFileSync(f16)], { type: 'audio/wav' }), 'speech.wav');
  const r = await fetch(`${a.stt}/v1/audio/transcriptions`, { method: 'POST', body: form });
  if (!r.ok) throw new Error(`STT ${r.status}: ${await r.text()}`);
  return (await r.json()).text ?? '';
}

// --gaps 20,60,300: idle-penalty mode. Each run waits each gap (seconds, no requests) and then
// synthesises only the second sentence, so first_ms is "first audio after N s idle".
const gaps = a.gaps ? a.gaps.split(',').map(Number) : null;
const jobs = [];
for (let run = 1; run <= Number(a.runs); run++) {
  if (gaps) for (const gap of gaps) jobs.push({ run, i: 1, text: sentences[Math.min(1, sentences.length - 1)], gap });
  else for (const [i, text] of sentences.entries()) jobs.push({ run, i, text, gap: 0 });
}
const sleep = (s) => new Promise((res) => setTimeout(res, s * 1000));

const rows = [];
for (const { run, i, text, gap } of jobs) {
  if (gap) await sleep(gap);
  const ctrl = new AbortController();
  const t0 = performance.now();
  const res = await fetch(`${a.url}/v1/audio/speech`, {
    method: 'POST', signal: ctrl.signal, headers: { 'content-type': 'application/json' },
    body: JSON.stringify({ model: 'tts', input: text, voice: a.voice, response_format: 'pcm' }),
  });
  if (!res.ok) throw new Error(`speech ${res.status}: ${await res.text()}`);
  const rate = Number(res.headers.get('x-sample-rate'));
  const parts = [];
  let first = null;
  try {
    for await (const chunk of res.body) {
      first ??= performance.now() - t0;
      parts.push(Buffer.from(chunk));
      if (a['cancel-after-first']) { ctrl.abort(); break; }
    }
  } catch (e) { if (!a['cancel-after-first']) throw e; }
  const total = performance.now() - t0;
  const pcm = Buffer.concat(parts);
  const audio = pcm.length / 2 / rate;
  const file = join(a.out, `${a.tag}-s${i + 1}-r${run}${gap ? `-g${gap}` : ''}.wav`);
  writeFileSync(file, wav(pcm, rate));
  const row = { run, sentence: i + 1, gap_s: gap, at: new Date().toISOString(), chars: text.length, rate, first_ms: Math.round(first), total_ms: Math.round(total), audio_s: +audio.toFixed(2), rtf: +(total / 1000 / audio).toFixed(3), file };
  if (a.stt && !a['cancel-after-first']) { row.heard = await transcribe(file); row.wer = +wer(text, row.heard).toFixed(3); }
  rows.push(row);
  console.log(JSON.stringify(row));
}
const firsts = rows.map((r) => r.first_ms).sort((x, y) => x - y);
console.log(JSON.stringify({ summary: true, n: rows.length, first_ms_median: firsts[Math.floor(firsts.length / 2)], first_ms_max: firsts.at(-1) }));
