## Chosen scope (lead, 2026-12-06; supersedes the draft below where they conflict)

**Owner input after the draft (via Skippy):** the owner wants the new Qwen4-35B-A3B leveraged with RAM offload of experts. Verified on Hugging Face 2026-12-06: `Qwen/Qwen4-35B-A3B` and `unsloth/Qwen4-35B-A3B-GGUF` exist (created 2026-12-03, Apache-2.0, MoE 256 experts / 8 routed + 1 shared, ~3B active, 1 MTP layer; Unsloth lists "MTP Q8_0 2.01 GB" as a separate row, check whether it is a sidecar file). GGUF sizes: UD-IQ3_XXS 28.7 GB, UD-IQ4_XS 32 GB, UD-IQ4_NL 33.1 GB, UD-Q4_K_M 35.2 GB. Dense alternative `unsloth/Qwen3.8-27B-GGUF` exists (UD-IQ4_XS 14.4 GB, fits 16 GB alone). The flags `--n-cpu-moe` and `--spec-type draft-mtp` were NOT in the model cards: confirm against `llama-server --help` and the installed llama.cpp build before relying on them.

**Stack decision (replaces the Ollama selection):** `llama-server` (llama.cpp, CUDA build, pinned release, portable zip under `C:\local-llm\bin`) is the primary candidate. Ollama is used only if a benchmark shows it exposes per-layer expert offload (not expected); it is no longer the default. vLLM stays deferred.
**Models (replaces the Qwen3-4B / Qwen2.5-Coder picks):**
- Primary, both roles: `Qwen4-35B-A3B` UD-IQ4_NL (coding quality) with experts offloaded to the 128 GB RAM: `-ngl 999 --n-cpu-moe N -fa on`, MTP speculative decoding if the build supports it; lower N until VRAM is full. Fallback quant UD-IQ3_XXS (more resident on 16 GB).
- Comparison in the benchmark: dense `Qwen3.8-27B` UD-IQ4_XS (fits GPU), and optionally a small resident voice model if the 35B misses the 500 ms first-token target (the decision gets made on measured data, not assumed).
- One server process, one model resident at a time for the prototype; a second llama-server instance (other port) only if the voice target needs a separate small model.
**Do NOT apply the "Nvidia FP16 unlock" (gpu-unlock / Windows UEFI port):** needs Secure Boot and BitLocker off, experimental on the 4080, decode gains nothing. Leave CUDA sysmem fallback alone, or turn it off for llama.cpp (record the choice in README).

**Trimmer verdicts (plan-trimmer, Sonnet), applied:**
- KEEP: S1 to S4 order, power-setting preservation + idle check (row 1), directory containment inspection (row 2), GPU-inference confirmation, reboot test, real `HostLLM.stream()` call, subnet-scoped firewall rule, `-DryRun` on state-changing scripts, `start.ps1` foreground path.
- CUT: `scripts/execution/Run.psm1` + `check.ps1` (use a ~20-line inline footer per script, copied verbatim from `scripts/owner/` conventions), frozen input hashes, rollback copy of previous binary, mocked-command tests, IPv6/port-forward/address-reservation checks, cached-vs-fresh prefix split, p95 except for warm voice.
- SHRINK: `host.json` kept only if the foreground launcher and WinSW config really share it; benchmark script is a simple loop (3 runs for warm voice only, one pass elsewhere); health check = alias/model list + one bounded completion; docs get a few lines each.
- DEFERRED to Docket: optional health extras, power-policy re-check hook after installs (README note now), 7B/small-model fallback measurements unless the targets are missed.
- Service identity: try LocalService; if the GPU is not visible under it, run as the current admin user (known Windows pitfall).
- No owner-ask row is cut or narrowed. Mode: prototype: first goal is one working endpoint (S1), hardening after.

## Amendment 2026-12-06 (owner priority change via Skippy): VOICE FIRST

Goal now: gpubox hosts the whole local voice stack (STT + LLM brain + TTS) so it can fully replace ElevenLabs at equal felt latency and quality; only then does the owner cut ElevenLabs. Coding use comes after voice. Scope and target of the original plan are otherwise unchanged (an amendment, not a re-plan; Skippy told after).
- **VRAM budget (16 GB shared by three models):** the LLM must NOT fill the card. S1 tunes `--n-cpu-moe N` for about 8-9 GB LLM + KV, leaving about 6-7 GB for STT (faster-whisper small/base, ~1-2 GB) and TTS (XTTS-v2 / F5-TTS, ~3-5 GB). Record real peak VRAM with all three warm.
- **S1 (running):** voice-tuned LLM endpoint: first token < 500 ms warm (client-measured, short voice prompt), MTP speculative decoding on if the build supports it, context 4096-8192, 1 slot, model kept resident (`--no-mmap`/keep warm), no thinking mode.
- **S1b: STT** under `C:\local-llm\` (venv/bin inside root): faster-whisper (CUDA) behind a streaming service (WhisperLive-style websocket for revisable partials) plus OpenAI-compatible `POST /v1/audio/transcriptions` for batch. Port 8081. Acceptance: real recorded owner utterance from devpc transcribed; warm final latency measured.
- **S1c: TTS** under `C:\local-llm\`: XTTS-v2 (cloning) and one challenger (F5-TTS or Chatterbox), one resident at a time; OpenAI-style `POST /v1/audio/speech` streaming raw PCM/chunked audio, plus `voice` selecting the reference clone. Port 8082. Acceptance: intelligible streamed audio from devpc; first-audio-chunk latency and peak VRAM measured. Voice-quality A/B vs ElevenLabs stays the owner's, run via CD's S3.
- **Endpoint contract (proposed to CD lead, to be agreed):** LAN-only 192.0.2.0/24; LLM `http://192.0.2.10:8080/v1` (OpenAI chat, stream), STT `http://192.0.2.10:8081` (ws partials + `/v1/audio/transcriptions`), TTS `http://192.0.2.10:8082/v1/audio/speech` (streaming), plus `GET /health` on each. Env on CD side: `VOICE_BRAIN_URL`, `VOICE_STT_URL`, `VOICE_TTS_URL` (names set by CD lead). Firewall rule extended to the three ports, same subnet scope.
- **Then:** S2 combined benchmark (STT -> LLM -> TTS end to end, warm and all three resident), S3 boot services for all three with health, S4 CD handoff, then coding model tuning.
- **Fit risk to measure, not assume:** the CD plan names XTTS-v2/F5/Chatterbox and faster-whisper as candidates measured on devpc; gpubox numbers replace those. The CD plan keeps Claude as the brain; a local LLM brain needs a quality comparison on CD's side, which this stack enables but does not decide.

## Amendment 2 2026-12-06 (Skippy correction): STT + TTS first, LLM optional

- ElevenLabs today does STT + TTS + turn-taking; the brain is already Claude (Skippy). Replacing ElevenLabs = STT + TTS (+ VAD/turn-taking) parity. The local LLM is an optional fast-path/fallback and is NOT on the cutover path: S1 stops at "one endpoint answering"; no LLM tuning. Order: S1 (LLM, wrap up) -> S1b STT -> S1c TTS -> S2 combined benchmark -> S3 boot services.
- **Parity bar (to agree with CD lead):** TTS in the Skippy voice (quality judged by owner A/B in CD's S3); streaming first audio < ~500 ms; STT accuracy on the owner's speech (CD's frozen real corpus).
- **Reference clips:** `scripts/voices/prepare-clips.ps1` picks 6 s / 10 s / 20 s reference clips with transcripts + a ~5 min comparison set, copied to `C:\local-llm\voices\`. Audio never committed.
- **Agreed with CD lead (command-deck-9f):** ports 8080/8081/8082, GET /health each, one TTS resident at a time; STT input 16 kHz mono PCM s16le over ws (and 16 kHz mono WAV for POST /v1/audio/transcriptions); TTS output raw PCM s16le 24 kHz mono streamed, real rate declared in a response header; CD sends only a `voice` id, the box owns the reference files; CD adds `VOICE_STT_URL` / `VOICE_TTS_URL` env vars. If a TTS candidate's native rate differs, resample server-side to 24 kHz or declare the rate.

## Amendment 3 2026-12-06 (owner ask via Skippy): gpubox also handles coding jobs

- New owner ask (row 4 below). Order stays: S1 wrap-up -> S1b STT -> S1c TTS -> **S1d coding endpoint** -> S2 combined benchmark -> S3 boot services. build-host's Ollama is being retired, so gpubox is the only local LLM host; CD later repoints its "local" engine at the coding endpoint.
- **S1d:** keep `llama-server` (Qwen4-35B-A3B, 8080, OpenAI-compatible) as the coding endpoint: tune context (>= 16k for code, measure KV cost), `--n-cpu-moe` for tok/s within a fixed VRAM budget, MTP if supported; one real coding task from a repo answered from devpc; report tok/s and prompt-processing speed.
- **VRAM budget:** STT + TTS always fit: LLM weights + KV capped at about 9 GB, STT ~1-2 GB, TTS ~3-5 GB, ~1 GB headroom; verify with all three warm via nvidia-smi.
- **Queue vs yield (decided on data in S2, prototype default now):** the voice path does not call this LLM (brain is Claude), so contention is GPU compute and memory bandwidth only. Default = coding jobs run on one slot and are never preempted; S2 measures STT final latency and TTS first-audio while a coding generation runs. If voice misses its bars under load, add a small gate: coding requests wait while STT/TTS report busy (voice yields nothing, coding yields), implemented as a tiny proxy in front of 8080, not a framework.

## Amendment 4 2026-12-06 (owner ask via Skippy): fine-tuning tooling, slice S1e

After the voice slices (S1b, S1c) and S1d: install and smoke-test only, NO training runs, all under `C:\local-llm\train\`, a separate venv per tool (isolated CUDA/torch), never disturbing the live STT/TTS/LLM services (smoke runs only when the GPU is idle or VRAM headroom allows; stop services only with a report).
- (a) LLM fine-tune: Unsloth QLoRA (native Windows if it works, else WSL2 with its files kept under `C:\local-llm\train\wsl\` via export/import of a dedicated distro); 1-step QLoRA smoke on a small Qwen (~1-4B).
- (b) TTS voice fine-tune tooling for the S1c winner (XTTS-v2 recipe and/or F5-TTS / Chatterbox finetune scripts): installed, version-pinned, and dry-run/import-checked.
- (c) `scripts/train/prepare-dataset.ps1`: skippy inputs -> segments + transcripts (via the gpubox STT) -> training set (LJSpeech-style metadata + wavs) under `C:\local-llm\train\data\`. Audio never committed.
- Report: what is installed, versions, and the exact commands for a first experiment. Mode: prototype.

## Owner asks (verbatim)

| # | Owner's words (verbatim, with source) | Slice | Real-data acceptance check | Status |
|---|---|---|---|---|
| 1 | "make sure it doesnt hibernate on you" — brief | S1, S3 | Actual box retains disabled sleep, hibernate and hybrid sleep, plus maximum-performance Wi-Fi settings, after installation, reboot and an idle interval exceeding its former sleep timeout. Endpoint still answers from devpc. | kept |
| 2 | "Make sure were working in a specific directory" — brief | S1–S4 | Inspect actual process working directories, downloaded binaries, model store, configuration, temporary files and logs: project-controlled files remain beneath `C:\local-llm\`; unavoidable Windows-managed locations are recorded in README. | kept |
| 3 | "a new qwen local model dropped that i want to leverage, it has quints ... which allows running part of it inside ram vs the gpu" — owner via Skippy | S1, S2 | Qwen4-35B-A3B GGUF actually serving from llama-server with experts offloaded to system RAM (`--n-cpu-moe`), answering from devpc; measured tok/s and VRAM/RAM split reported. | kept |
| 6 | "make sure gpubox gets pinned on the network. and we will likely need to setup tailsscale for it aswell" — owner via Skippy | S1f | UniFi DHCP reservation 00:00:00:00:00:02 -> 192.0.2.10 reads back; Tailscale on gpubox (hostname gpubox, unattended at boot) shows in `tailscale status` from devpc; model services firewall-scoped to 192.0.2.0/24 + 100.64.0.0/10. | kept |
| 5 | "lets get the tooling for that downloaded so we have it, we will likely want to experiment with doing that especially for the skippy voice" — owner via Skippy | S1e | Tooling installed under `C:\local-llm\train\` and smoke-tested (1-step QLoRA on a small Qwen; TTS finetune tooling importable/dry-run; dataset-prep script builds a training set from skippy inputs with transcripts); live voice services undisturbed. No training runs. | kept |
| 4 | "Ill want gpubox model to handle coding jobs if needed. ontop of handling voice" — owner via Skippy | S1d, S2 | A real repo coding task answered from devpc via 8080 while STT/TTS stay resident; voice latency bars still met during a coding generation (or the gate is added). | kept |

## Goal

Provision gpubox-os as a LAN-only, OpenAI-compatible coding and voice-candidate LLM host, starting with one working endpoint and then adding measured model capacity and unattended boot operation. Keep project files beneath `C:\local-llm\` and preserve its existing power settings.

Diagnosis: none (new infrastructure setup; no reported regression).

## Placement

> **SUPERSEDED (2026-12-06, as built):** the Placement table and Serving choice below are the original draft. Built: **llama.cpp `llama-server`** (b13024, qwen4-35b-a3b UD-IQ4_NL, MTP, `--n-cpu-moe 31`), not Ollama; no `scripts/models/` and no shared `scripts/execution/Run.psm1` (each script carries an inline run block, see STRUCTURE.md). Slices S1..S1h, S2, S3 added `scripts/{stt,tts,voices,livekit,train}/` plus voice-service/LiveKit services. The live file list is `STRUCTURE.md` Layout; the runbook and results tables are `README.md`. Chosen scope + Amendments above win over everything below.

This repository has no application source root: `STRUCTURE.md` assigns implementation to `scripts/<area>/`. Keep each file below approximately 800 lines.

| Path | Responsibility |
|---|---|
| `scripts/host/prepare.ps1` | Establish directories; inspect hardware, OS, available disk and power settings; preserve or restore the required power policy. |
| `scripts/serving/install.ps1` | Download and verify a pinned portable Ollama release. |
| `scripts/serving/start.ps1` | Launch foreground Ollama with explicit working directory and process-scoped environment. Used for the first endpoint. |
| `scripts/serving/host.json` | Shared deployment settings and pinned artifact references; consumed by installation, foreground launch and service generation. |
| `scripts/models/install.ps1` | Pull selected models, record resolved digests and create context-limited voice/coding aliases. |
| `scripts/network/configure.ps1` | Manage the narrowly scoped Windows Firewall rule and inspect conflicting effective rules. |
| `scripts/service/install.ps1` | Install/configure a pinned WinSW wrapper, generate its configuration and register the boot service. |
| `scripts/health/check.ps1` | Check API availability and actual inference; optionally check local service, GPU, paths and power state. |
| `scripts/benchmark/run.ps1` | Measure streamed requests from devpc using supplied real conversation/code inputs. |
| `scripts/execution/Run.psm1`, `scripts/execution/check.ps1` | Small shared execution/status/path contract and its focused checks. No deployment orchestration framework. |
| `README.md`, `STRUCTURE.md`, `docs/{ARCHITECTURE,DECISIONS,FEATURES,GOTCHAS}.md` | Runbook and verified operational facts. |

No existing code requires extraction. Preserve `scripts/owner/` verbatim: its wrapper requires an ancestor `.git` or `package.json`, which a copied deployment lacks. The deployment helper deliberately accepts the fixed box root instead of inventing a repository marker.

All operational entry scripts accept `-DryRun`, work independently of the caller’s directory, check native exit codes, and finish with `OK`/`FAILED` plus exit status. Dry runs perform no operational changes; any logging stays inside an existing approved root.

**Serving choice:** use native portable **Ollama** first. Its Windows documentation supports standalone deployment, Windows 10 22H2+, and NVIDIA drivers newer than the box’s documented minimum requirement; verify the actual OS build and GPU execution before changing drivers. [Ollama Windows documentation](https://docs.ollama.com/windows)

| Option | Decision and tradeoff |
|---|---|
| Ollama | Selected: model management and one OpenAI-compatible address keep this prototype small. Its scheduler does not guarantee voice priority. |
| llama.cpp server | Optional fallback for explicit GPU/context controls or a demonstrated Ollama limitation; do not install a second stack initially. It provides compatible chat endpoints. [Server documentation](https://github.com/ggml-org/llama.cpp/blob/master/tools/server/README.md) |
| vLLM in WSL | Defer: Linux/WSL, CUDA packaging, boot lifecycle and networking add work without an established household-throughput need. [Installation requirements](https://docs.vllm.ai/en/latest/getting_started/installation/gpu/index.html?device=cuda) |

Use these concrete, currently available starting models; they are capacity choices, not claims of best quality:

| Role | Model and quantisation | Configured context | Residency |
|---|---|---:|---|
| Voice | `qwen3:4b-instruct-2507-q4_K_M`, Q4_K_M, approximately 2.5 GB | 4,096 tokens | Keep warm once requested; non-thinking Instruct variant suits the text-delta client. |
| Coding | `qwen2.5-coder:14b-instruct-q4_K_M`, Q4_K_M, approximately 9 GB | 8,192 tokens | Expected to fit alone; dual residency is plausible but must be measured. |
| Capacity fallback | `qwen2.5-coder:7b-instruct-q4_K_M`, Q4_K_M, approximately 4.7 GB | 8,192 tokens | Use if the 14B pair spills, evicts or causes unacceptable contention. |

Sources: [voice quantisation](https://ollama.com/library/qwen3:4b-instruct-2507-q4_K_M), [non-thinking model card](https://huggingface.co/Qwen/Qwen3-4B-Instruct-2507), [14B coding](https://ollama.com/library/qwen2.5-coder:14b-instruct-q4_K_M), [7B coding](https://ollama.com/library/qwen2.5-coder:7b-instruct-q4_K_M).

Model download sizes exclude KV cache, runtime allocations and Windows display usage. Start with one parallel request per model, at most two loaded models, and explicit contexts. Concurrent GPU residency requires both models to fit. [Ollama scheduling documentation](https://github.com/ollama/ollama/blob/main/docs/faq.mdx)

## Sequence

1. **S1 — essential: one voice endpoint.**
   - Establish `C:\local-llm\{bin,downloads,models,config,logs,scripts,tmp,state,benchmarks}`. Copy scripts using existing SSH/SCP access; Git installation is unnecessary.
   - Capture OS build, GPU/driver, free space and current power settings. Preserve disabled sleep/hibernate/hybrid sleep and maximum-performance Wi-Fi, including adapter power management where supported. Repeat after any Windows/driver installation.
   - Install pinned portable Ollama. Set `OLLAMA_MODELS`, process profile/cache/temp locations and working directory beneath the root before the first execution. Disable cloud features.
   - Create alias `household-voice` with the specified context. Run on loopback first; establish a firewall allow rule for TCP 11434, local address `192.0.2.10`, remote subnet `192.0.2.0/24`, before binding to the LAN address. Inspect broader overlapping allows; preserve unrelated SSH access. Do not configure port forwarding or IPv6 listeners.
   - **Acceptance:** devpc receives nonempty streamed content and completion from `http://192.0.2.10:11434/v1/chat/completions`; GPU inspection confirms inference uses the RTX 4080. Actual files and process paths satisfy the directory rule.
   - Existing callers changed: none.

2. **S2 — essential: coding model and small benchmark.**
   - Create `household-code`; record model digests, aliases, contexts and runtime version. Keep requested models resident using the server keep-alive setting; report boot/cold loading separately.
   - Benchmark ten real owner voice turns with their actual preceding context, plus three actual repository coding requests. Freeze inputs and hashes outside version control; never substitute generated prompts for owner-data acceptance.
   - Run three repetitions per condition: cold, warm voice alone, warm coding alone, and voice during coding. Record client-observed first nonempty content latency, completion time, server-reported generated tokens/s, prompt size, peak VRAM, eviction and CPU offload. Separate cached-prefix and fresh-context results.
   - Felt targets: warm voice median first content below approximately **500 ms**, with p95 reported; coding **30 generated tokens/s** is an initial usability target, not a promised result. Check answer usefulness alongside speed. A miss is recorded as a miss.
   - **Acceptance:** both aliases answer real tasks; report establishes whether the 14B/4B pair remains fully GPU-resident and how contention affects voice. If necessary, measure the 7B coding fallback. Do not silently reduce contexts or claim simultaneous low latency from residency alone.
   - Existing callers changed: none.

3. **S3 — essential: unattended service and recovery.**
   - Wrap `ollama serve` directly with pinned WinSW, automatic delayed startup, bounded restart recovery, explicit environment/working directory and rotating logs. Use a dedicated service identity such as LocalService with access to the deployment root; verify GPU inference under that identity. WinSW supplies supervision. [WinSW documentation](https://github.com/winsw/winsw)
   - Generate service settings from the same configuration as foreground launch. Stop the foreground instance before service startup. Preserve the previous binary/configuration for rollback.
   - Health distinguishes HTTP liveness from readiness: list expected aliases and perform a bounded real completion. Cold readiness may load a model and must be reported honestly.
   - **Acceptance:** reboot without interactive login; from devpc, confirm both models answer, power settings remain correct and log paths stay rooted. Exercise service restart and an idle interval exceeding the previous sleep timeout. Verify effective firewall scope; use a real off-subnet client for rejection when available, otherwise mark that probe unverified.
   - Existing callers changed: foreground operation transfers to the service.

4. **S4 — essential: Command Deck handoff and runbook.**
   - In its local voice-service environment, set `VOICE_BRAIN_URL=http://192.0.2.10:11434/v1`, `VOICE_BRAIN_MODEL=household-voice`, and `VOICE_BRAIN_TIMEOUT_S=30`.
   - Exercise existing `voice_service.host.llm.HostLLM.stream()` against the real endpoint with an owner transcript. It appends `/chat/completions`, sends streaming messages and consumes `delta.content`; model context and generation policy therefore belong in the server profile.
   - **Acceptance:** that actual client yields substantive content and completes successfully. Record setup, benchmark results, restart/rollback commands and observed installer exceptions.
   - Existing callers configured: LiveKit and Pipecat compositions share `HostLLM`; no client source change is required.

## Tests

Add focused plain-PowerShell checks in `scripts/execution/check.ps1` for execution from an unrelated directory, missing prerequisites, native failures, final status/exit codes, root containment and dry-run suppression of downloads, model pulls, service changes and firewall changes.

Use actual-host checks for GPU allocation, reboot survival, power policy and firewall behavior. Mocked command tests do not establish those outcomes. No application build or broad new test framework is needed.

## Verification

Nothing was installed, built or tested during planning.

The implementer must:

- Run the existing harness check on devpc: `powershell -NoProfile -ExecutionPolicy Bypass -File scripts\owner\owner-run.test.ps1`.
- Run the new execution checks and each operational script with `-DryRun` before applying its slice.
- From devpc run the proposed health command: `powershell -NoProfile -File scripts\health\check.ps1 -BaseUrl http://192.0.2.10:11434/v1`.
- Run the proposed benchmark command: `powershell -NoProfile -File scripts\benchmark\run.ps1 -BaseUrl http://192.0.2.10:11434/v1 -Manifest <real-input-manifest> -Runs 3`.
- In Command Deck, run documented configuration validation: `uv run --directory src/voice-service python -m voice_service.main check`, then the real `HostLLM` request. The configuration check alone never contacts the endpoint.
- Before item writes, run `docket guide`; use filtered `dk list --json` and `dk show --json`, claim in the implementation worktree, release when finished, and run `dk check` before pushing.

## Validation

Validation: none (infra setup; post-apply check is the benchmark plus the endpoint answering from devpc).

## Docs

- `README.md`: exact deployment directory, SSH access, commands, endpoint/model settings, service lifecycle, rollback and unavoidable Windows-managed registry/service/driver locations.
- `STRUCTURE.md`: new responsibility directories and actual review date.
- `docs/ARCHITECTURE.md`: LAN clients → Ollama → GPU; separate LLM hosting from speech/media services.
- `docs/DECISIONS.md`: stack selection, pinned artifacts, measured model/residency choice and trusted-LAN tradeoff.
- `docs/FEATURES.md`: only verified capabilities, including measured cold/warm behavior.
- `docs/GOTCHAS.md`: context/VRAM limits, Wi-Fi latency, power-policy rechecks, service-profile paths and Command Deck prototype limitations.

## Open questions / assumptions

- Assume the address remains `192.0.2.10`; verify its reservation or stability before treating it as a durable endpoint.
- The LAN is the trust boundary. Ollama’s local API does not authenticate the supplied API-key placeholder; the subnet restriction is therefore material. [OpenAI compatibility documentation](https://docs.ollama.com/api/openai-compatibility)
- The older Command Deck plan retains Claude as the production brain and assumes larger/Linux hardware. Current code already supports a configurable local endpoint, but its service entry point remains a configuration checker. This brief provisions and verifies a local voice candidate; production phone cutover, Claude-equivalent memory/tools and speech-model colocation remain separate work.
- If real owner transcripts are unavailable, complete provisioning but leave the owner-data benchmark acceptance pending.
- Filtered Docket discovery returned `DOCKET_NOT_A_REPO` in this planning environment. No items were modified; implementation needs a valid worktree before item writes.
## Amendment 5 2026-12-06 (CD lead + Skippy): LiveKit server and voice-service on gpubox

After S2: **S1g** LiveKit server (pinned native Windows release, WinSW service `local-llm-livekit`, TCP 7880/7881 + UDP 50000-50100 firewalled to 192.0.2.0/24 + 100.64.0.0/10, `C:\local-llm\livekit\livekit.yaml` use_external_ip false, node_ip 192.0.2.10, key/secret in `C:\local-llm\config\secrets\livekit.env`, never in git; acceptance: test token connects from devpc over LAN). **S1h** voice-service (deploy copy `C:\local-llm\voice-service`, uv venv, service `local-llm-voice` on 4390, `scripts/voice-service/deploy.ps1`; secret in `config\secrets\voice.env`), when CD supplies the merged SHA, run command and env. Same boot-service pattern as S3, health check extended.
- **Tailnet media check (Skippy, 2026-12-06):** Tailscale gives every node an IPv6 (fd7a:115c:a1e0::/48), and LiveKit media connected over it from devpc; node_ip only forces IPv4. Not solving ICE now. Command Deck's S8 real-phone test must include one session over Tailscale off Wi-Fi (mobile data) and record the result; file a P2 here if it fails.
