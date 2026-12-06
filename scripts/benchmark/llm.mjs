// One streamed coding request to llama-server (devpc, Node 22). Prints "GENERATING <ms>" when the
// first content token arrives (so a caller can start voice probes during generation), then one JSON
// line with client timings and llama-server's own `timings` (prompt and generation tok/s).
//   node llm.mjs --url http://192.0.2.10:8080 --file <repo file> [--max-tokens 600]
import { readFileSync } from 'node:fs';
import { basename } from 'node:path';
import { parseArgs } from 'node:util';

const { values: a } = parseArgs({
  options: {
    url: { type: 'string', default: 'http://192.0.2.10:8080' },
    file: { type: 'string' },
    'max-tokens': { type: 'string', default: '600' },
  },
});
const code = readFileSync(a.file, 'utf8');
const prompt = `Here is ${basename(a.file)} from my repository:\n\n\`\`\`\n${code}\n\`\`\`\n\n` +
  'Review it as a senior engineer: list the three most important bugs or risks with line references, ' +
  'then rewrite the weakest function with your fixes applied, as complete code.';

const t0 = performance.now();
const res = await fetch(`${a.url}/v1/chat/completions`, {
  method: 'POST', headers: { 'content-type': 'application/json' },
  body: JSON.stringify({ model: 'qwen4-35b-a3b', stream: true, max_tokens: Number(a['max-tokens']),
    messages: [{ role: 'user', content: prompt }] }),
});
if (!res.ok) throw new Error(`llm ${res.status}: ${await res.text()}`);
let first = null, timings = null, chars = 0, buf = '';
const dec = new TextDecoder();
for await (const chunk of res.body) {
  buf += dec.decode(chunk, { stream: true });
  let nl;
  while ((nl = buf.indexOf('\n')) >= 0) {
    const line = buf.slice(0, nl).trim(); buf = buf.slice(nl + 1);
    if (!line.startsWith('data:') || line === 'data: [DONE]') continue;
    const m = JSON.parse(line.slice(5));
    const text = m.choices?.[0]?.delta?.content ?? '';
    if (text && first === null) { first = performance.now() - t0; console.log(`GENERATING ${Math.round(first)}`); }
    chars += text.length;
    if (m.timings) timings = m.timings;
  }
}
const wall = (performance.now() - t0) / 1000;
console.log(JSON.stringify({ llm: true, file: basename(a.file), first_token_ms: Math.round(first), wall_s: +wall.toFixed(2), chars,
  prompt_n: timings?.prompt_n, prompt_tps: timings && +timings.prompt_per_second.toFixed(1),
  predicted_n: timings?.predicted_n, gen_tps: timings && +timings.predicted_per_second.toFixed(1) }));
