# GOTCHAS

## LLM / host (8080)
- **Processes started over SSH die with the session.** Windows OpenSSH puts session children in a job object. Long runs (downloads, the server) are launched through WMI `Win32_Process.Create` (`start.ps1 -Background`), which also means they do NOT inherit the caller's environment: the hidden launcher re-runs `start.ps1` in foreground mode so the rooted TEMP/cache variables are set inside it.
- **Windows PowerShell 5.1 + `$ErrorActionPreference='Stop'` + native stderr = exception.** `powercfg` prints "does not exist" on stderr; wrap native calls with `Continue` (the run block's `Invoke-Native` does).
- **No Wi-Fi "Power Saving Mode" in this box's power plan** (subgroup `19cad1e3-...` absent). The only Wi-Fi power control is the adapter's "Allow the computer to turn off this device" box, i.e. WMI `root\wmi MSPower_DeviceEnable`; `Set-NetAdapterPowerManagement` on Windows 10 has no parameter for it. It was Enabled until `prepare.ps1` cleared it on 2026-12-06.
- **Qwen4 GGUFs are two files**: `-00001` is the model, `-00002` is the 11.5 GB per-layer n-gram ("engram") table, identical across quants UD-IQ1_S..UD-Q4_K_XL. Both must sit side by side unless `--ple` points elsewhere. Keep the table in RAM with `-ot per_layer_token_embd=CPU`. MTP is inside every quant (the `MTP/` file on HF is not needed).
- **llama-server `--fit` defaults to on** and rewrites unset placement arguments; `start.ps1` passes `--fit off` so `--n-cpu-moe` is what decides the VRAM split.
- **Thinking is on by default** for Qwen4 (`reasoning_effort=high`); for voice, the server starts with `--reasoning off`, otherwise first content waits behind the reasoning stream.
- **VRAM is shared with STT/TTS** (ports 8081/8082 later): don't lower `-NCpuMoe` to fill the card.
- **`--moe-cache-mib` slows decode on this box** (512 MiB: 62 -> 50 tok/s) despite Unsloth's 16 GB-card advice; keep it off unless re-measured.
- **`--reasoning off` is only the default:** a request with `"chat_template_kwargs": {"enable_thinking": true}` turns thinking back on. On a short coding question it spent a 4000-token budget reasoning and returned no answer (80 s).
- **PowerShell is token-dense:** ~3 bytes per token (two 10-13 KB scripts = 6.9k tokens). Size coding prompts with `POST /tokenize`, not file size.
- **`powershell -File script.ps1 -List a,b` passes one string `"a,b"`**, not an array; scripts that take lists over SSH split on commas themselves (`llm-sweep.ps1 -Settings`).
- **`--parallel 2` splits speed, not adds it:** two concurrent coding requests ran at ~34 tok/s each vs 55 alone (aggregate +24%), and prompt processing halves per request.
- **Hugging Face downloads can stall** on one CDN connection (seen 2026-12-06: ~1.8 MB/s instead of ~45 MB/s). `install.ps1` passes `--speed-limit 1000000 --speed-time 60` so curl drops a slow connection and retries with resume (`-C -`); rerunning the script also resumes from the `.part` file.
- **nvidia-smi shows `[N/A]` per-process VRAM on this WDDM card.** Use `(Get-Counter "\GPU Process Memory(*)\Dedicated Usage").CounterSamples` (instances are `pid_<pid>_...`). llama-server's "Shared Usage" (~13 GB) is pinned host memory for the RAM-side experts, not VRAM.
- **The GPU is shared:** STT and TTS Python services from `C:\local-llm\stt\` and `C:\local-llm\tts\` already hold ~5 GB. Check the counter above before raising the LLM's VRAM.

- **Tailscale's installer adds its own inbound rule `Tailscale-In`** (any program/port/protocol, local address = the box's tailnet IPs only, Domain/Private profiles). So every tailnet peer reaches every listening port on 192.0.2.30, not just 8080-8082; the `local-llm tailnet` rule is redundant with it but kept as the explicit record. LAN exposure of 8080 is only `local-llm TCP 8080` (the other "any port" inbound allows on the box are per-app AppContainer rules for Store apps).

## STT (8081)
- **WhisperLive finals come from its own repetition endpointer**: a partial becomes final after it repeats `same_output_threshold` times unchanged (upstream default 10 = ~3.5 s after speech ends; we default to 3 = median ~1 s, worst ~3.5 s when punctuation flips). For snappy turn-taking the client should send `END_OF_AUDIO` when its own VAD ends the turn (final in ~0.2 s), which closes that stream.
- **First partial needs >= 1 s of audio** (WhisperLive waits for a 1 s chunk), so partials start ~1.2 s in.
- **cuBLAS for CTranslate2 on Windows comes from the `nvidia-cublas-cu12` wheel** (pinned 12.6 for driver 560); `server.py` adds its `bin` to the DLL search path before importing ctranslate2. cuDNN 9 ships inside the ctranslate2 wheel.
- **Per-process VRAM shows `[N/A]` on WDDM**; measure STT by total `memory.used` before/after load.
- **`small` mishears domain words** ("dots" for "darts"); `distil-large-v3` inserted words; `large-v3-turbo` had no errors on the test excerpts beyond the invented name, at ~1.95 GB.

## TTS (8082)
- **coqui-tts 0.28.0 needs `transformers==5.20.2`**: with 5.26 XTTS streaming crashes (`past_key_values` is None in `gpt_inference.py`). It also imports `six` without declaring it. Both pinned in `requirements-xtts.txt`.
- **`uv --torch-backend cu126` resolves every torch-family package from the PyTorch index**, which has no Windows `torchcodec` 0.7 wheel; `requirements-f5.txt` takes the PyPI wheel by URL + hash.
- **First TTS request after idle is slower because the GPU clocks drop** (RTX 4080 at 210 MHz / P8 within ~1 s of idle): first chunk 297-469 ms server-side vs ~170 ms back-to-back. A 15 s first-chunk keep-warm did not help; a 5 s full-synthesis keep-warm helped a little (156-313 ms); locking the clock floor (`nvidia-smi -lgc 1500,3165`, `scripts/service/gpu-clock.ps1`) brought it to 156-391 ms, median ~200. `-lgc` needs admin (LocalService is refused) and is lost on reboot, hence the SYSTEM startup task. Remaining >500 ms client samples are Wi-Fi (up to ~350 ms network on one request); compare against the server log line `first chunk N ms after request` before blaming compute.
- **Other clients hit the TTS too:** the TTS log showed first-chunk lines at times no probe was running (04:08-04:12 CT on 2026-12-06); match probe timestamps when reading server lines.
- **F5-TTS first chunk = the whole first text batch** (upstream splits a short first batch, then synthesises it fully): ~1 s at NFE 32. Fewer ODE steps would cut it (untested).
- **`start.ps1 -Background` logs twice**: the launcher writes `tts-start-<t>.log`, the hidden server writes the next-second `tts-start-<t+1>.log`; read the later-named one for server errors.
- **Per-process VRAM shows `[N/A]` on WDDM**: measure the engine by total `memory.used` before/after load and after a synthesis (PyTorch keeps its cache).

## Boot services (S3)
- **LocalService reaches the GPU** (session-0 service, WDDM): torch saw the RTX 4080 under both LocalService and LocalSystem, so no user account or password is needed. LocalService can write under `C:\local-llm\` because the root inherits `Authenticated Users: Modify` from `C:\`.
- **`sc.exe config ... password= ""` from PowerShell drops the empty argument** and sc prints its usage; for built-in accounts pass only `obj= "NT AUTHORITY\LocalService"`.
- **SCM failure actions repeat the LAST action forever**, so the WinSW list ends with `<onfailure action="none"/>` to bound restarts (3 per hour, `resetfailure`).
- **`start.ps1 -Stop` with nothing running threw** (`$procs = Get-ServerProcess` is `$null` under StrictMode, `.Count` fails); fixed with `@(...)`. run.ps1 calls `-Stop` before every launch to clear orphans.
- **Killing only the venv launcher `python.exe` would orphan the real interpreter** (venv `python.exe` spawns the base CPython as a child) and keep the port; run.ps1's stale-instance stop covers that on the restart.
- **WinSW's `.out.log` shows 0 bytes in `dir` while it is being written**; read it with `Get-Content -Tail`.

## LiveKit (7880, S1g)
- **livekit-server prints a Go stack trace at every start on Windows** (`hwstats.newPlatformCPUMonitor` / `cpu_null.go`, then "Windows detected, capacity management is unavailable"). It is a warning, not a crash: the server keeps running. Don't chase it when reading `livekit\logs\local-llm-livekit.out.log`.
- **The secret is never in `livekit.yaml`:** livekit-server reads `LIVEKIT_KEYS="<key>: <secret>"` from its environment, which `run.ps1 -Service livekit` sets from `config\secrets\livekit.env`. The env file is only readable by SYSTEM, Administrators and LocalService; `C:\local-llm` otherwise inherits `Authenticated Users: Modify` from `C:\`, so the secrets folder has inheritance removed.
- **`node_ip` hides the tailnet IPv4.** With `use_external_ip: false` + `node_ip: 192.0.2.10` the server maps every IPv4 host candidate to 192.0.2.10 (NAT1To1), so 192.0.2.30 is never offered. Tailscale IPv6 (`fd7a:...`) host candidates are still offered, and devpc's media actually connected over them (the `Tailscale-In` rule admits any port on the tailnet IPs; our rule's `100.64.0.0/10` covers IPv4 only).
- **Killing `livekit-server.exe` counts toward the 3-restarts-per-hour budget**; `Restart-Service` does not. Back in ~11 s after a kill (10 s restart delay), <1 s after `Restart-Service`.
- **Command Deck's `check-livekit.ps1` dot-sources `scripts\mobile\signing\owner-run.ps1`, which needs a `.git` or `package.json` above it**; to run it on the box from a temp copy, put a stub `package.json` at the copy's root.

## voice-service host (4390, S1h)
- **`local-llm-voice` is Manual and Stopped on purpose until Command Deck deploys the code**; `run.ps1 -Service voice` exits 1 ("not deployed") if the venv python is missing, so a stray start does not loop. `install.ps1 -Service voice -Finalize` (after the first good deploy) switches it to delayed-auto with 3 restarts/hour via `sc.exe` without touching the running service; re-running `install.ps1 -Service voice` resets it to Manual/Stopped.
- **`voice.env` secret is create-once**: `voice-install.ps1` keeps an existing `config\secrets\voice.env`; delete it deliberately to rotate (CD must then re-read it).
- **An unrelated enabled inbound rule `ms-resource:AppTitle` (all profiles, ports 4381-4390) already covers 4390**; `lan-rule.ps1` (voice rule) lists it as an overlap and does not change it.

## Fine-tuning tooling (S1e, `C:\local-llm\train\`)
- **Unpinned `unsloth` resolves to 2025.7.2 on Windows + cu126**, whose import fails (`ConstantLengthDataset` gone from trl 1.19). The cause: `unsloth-zoo >= 2026.12.2` needs `torchao >= 0.13`, and `--torch-backend cu126` takes torchao from the PyTorch index, which has no Windows wheel. `requirements-unsloth.txt` takes PyPI's pure-Python torchao by URL + hash and pins the whole resolved set.
- **triton-windows must match torch**: uv picks 3.9 for torch 2.8; pin `triton-windows==3.4.x` (the torch 2.8 pairing).
- **No WSL on the box** (`wsl -l -v` prints only usage: the feature is not installed). Unsloth runs natively; WSL would need a Windows feature install + reboot.
- **F5-TTS `finetune_cli` resolves `data\` and `ckpts\` relative to the package** (`files("f5_tts")/../../data/<name>_pinyin`), so the f5-ft venv installs the 1.2.0 release source editable (`train\src\F5-TTS-1.2.0`); a wheel install would put them under the venv's `Lib\`. Its `prepare_csv_wavs` wants header `audio_file|text` and ABSOLUTE wav paths (`metadata_f5.csv`).
- **The XTTS recipe drops clips longer than `max_wav_length`** (demo default 11.6 s); `xtts_ft.py --max-audio-seconds` defaults to 15 because the skippy ft items run 11-15 s. Longer means more VRAM.
- **Fine-tuning needs the GPU to itself**: with LLM + STT + TTS warm only ~2.7 GB is free. Stop `local-llm-llm` for any training; for a real TTS fine-tune stop `local-llm-tts` too (and `local-llm-stt`/`local-llm-voice` if the run needs more), then restart them.
- **Windows PowerShell 5.1 `Set-Content -Encoding UTF8` writes a BOM**; the Coqui `coqui` formatter then fails its `audio_file` header assert. `install-tts-ft.ps1` writes CSVs with `UTF8Encoding($false)`.
- **The Coqui XTTS loader needs every wav under the CSV's folder** (`Path(audio_file).relative_to(root_path)`); absolute paths elsewhere raise "is not in the subpath of".
- **Unsloth smoke access violation did not reproduce.** Twice on 2026-12-06 `install-unsloth.ps1 -Smoke` crashed inside `datasets` fingerprint pickling of the tokenizer (`UnslothSFTTrainer._prepare_dataset`) while `smoke_llm.py` run directly passed; afterwards the installer smoke passed 3 of 3 (incl. `-X faulthandler`, same env and cwd, stdout piped through PowerShell `2>&1`), so it is not the PowerShell capture or the env. Both crashes were the first runs after install, during the LLM-stopped GPU windows; the likely trigger is a cold first run (empty `unsloth_compiled_cache`/datasets cache), unproven. If it returns, run the working command directly and capture the trace: `unsloth\venv\Scripts\python.exe -X faulthandler -I scripts\train\smoke_llm.py --model unsloth/Qwen3-1.7B-unsloth-bnb-4bit --out runs\smoke-llm`.
- **XTTS smoke peaks at ~10.4 GiB VRAM (batch 2)**: needs the LLM stopped (13.6 GB used with everything up) but fits with TTS/STT still running.
- **`xtts_ft.py` result JSON needs `default=str`**: the trainer returns `Path` objects.
- **XTTS fine-tune hangs on Windows with DataLoader workers > 0** (2026-12-06): after epoch 2 a new python worker respawned every ~4 s and training never finished, holding the LLM/TTS/voice down for 40 min. `xtts_ft.py` now forces `num_loader_workers=0` (also 3x faster: 15 s/epoch). `run-xtts-ft.ps1` has a hard trainer timeout (3x expected) and a 4-min no-progress watchdog; a window that stops services always restores them in a `finally`.
- **XTTS runaway on very short inputs** ("No." made 7.5 s of babble vs 1.5 s, STT WER 18 after the fine-tune). Engine option `-MaxSecPerChar` (cap = 1.5 s + 0.15 s/char) is OFF by default and set only on the :8083 test instance; if the fine-tune is adopted it must be enabled on the live TTS too.
