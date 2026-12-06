// Coding-client checks against llama-server (devpc, Node 22), the way an OpenAI-compatible coding
// client talks to it:
//   tools: one get_file tool round trip (model must answer with OpenAI tool_calls, we run the tool on
//          the local repo file and send the result back, model answers from it);
//   think: the same coding question with thinking off and on (chat_template_kwargs.enable_thinking),
//          printing time, tokens and the answer for a side-by-side read.
//   node coding-probe.mjs --mode tools|think [--url http://192.0.2.10:8080] [--root <repo scripts dir>]
import { readFileSync } from 'node:fs';
import { join, dirname } from 'node:path';
import { fileURLToPath } from 'node:url';
import { parseArgs } from 'node:util';

const { values: a } = parseArgs({ options: {
  mode: { type: 'string', default: 'tools' },
  url: { type: 'string', default: 'http://192.0.2.10:8080' },
  root: { type: 'string', default: dirname(dirname(fileURLToPath(import.meta.url))) },
} });

async function chat(body) {
  const t0 = performance.now();
  const res = await fetch(`${a.url}/v1/chat/completions`, { method: 'POST', headers: { 'content-type': 'application/json' },
    body: JSON.stringify({ model: 'qwen4-35b-a3b', ...body }) });
  if (!res.ok) throw new Error(`llm ${res.status}: ${await res.text()}`);
  const j = await res.json();
  return { ...j, wall_s: +((performance.now() - t0) / 1000).toFixed(2) };
}

if (a.mode === 'tools') {
  const tools = [{ type: 'function', function: { name: 'get_file', description: 'Read a file from the repository scripts folder.',
    parameters: { type: 'object', properties: { path: { type: 'string', description: 'Path relative to scripts/, e.g. serving/start.ps1' } }, required: ['path'] } } }];
  const messages = [{ role: 'user', content: 'Which port does scripts/serving/start.ps1 use by default, and which flag turns thinking off? Use the get_file tool to read it.' }];
  const r1 = await chat({ messages, tools, max_tokens: 300 });
  const m1 = r1.choices[0].message;
  console.log(JSON.stringify({ step: 1, finish_reason: r1.choices[0].finish_reason, tool_calls: m1.tool_calls, content: m1.content, wall_s: r1.wall_s }));
  if (!m1.tool_calls?.length) { console.log('RESULT tool_calls: NO'); process.exit(1); }
  messages.push(m1);
  for (const c of m1.tool_calls) {
    const path = JSON.parse(c.function.arguments).path.replace(/^scripts[\\/]/, '');
    messages.push({ role: 'tool', tool_call_id: c.id, content: readFileSync(join(a.root, path), 'utf8') });
  }
  const r2 = await chat({ messages, tools, max_tokens: 300 });
  console.log(JSON.stringify({ step: 2, finish_reason: r2.choices[0].finish_reason, content: r2.choices[0].message.content, wall_s: r2.wall_s }));
  console.log('RESULT tool_calls: YES');
} else {
  const q = 'In PowerShell 5.1, why does `$x = Get-Process foo -ErrorAction SilentlyContinue; $x.Count` throw under ' +
    'Set-StrictMode -Version 2.0 when no process matches, and what is the idiomatic fix? Answer with a short explanation and code.';
  for (const think of [false, true]) {
    const r = await chat({ messages: [{ role: 'user', content: q }], max_tokens: 4000, chat_template_kwargs: { enable_thinking: think } });
    const m = r.choices[0].message;
    console.log(`=== thinking ${think ? 'on' : 'off'}: wall ${r.wall_s} s, completion tokens ${r.usage.completion_tokens}, ` +
      `reasoning chars ${(m.reasoning_content ?? '').length}, gen tok/s ${r.timings?.predicted_per_second?.toFixed(1)}`);
    console.log(m.content);
  }
}
