# GOTCHAS

- **Processes started over SSH die with the session.** Windows OpenSSH puts session children in a job object. Long runs (downloads, the server) are launched through WMI `Win32_Process.Create` (`start.ps1 -Background`), which also means they do NOT inherit the caller's environment: the hidden launcher re-runs `start.ps1` in foreground mode so the rooted TEMP/cache variables are set inside it.
- **Windows PowerShell 5.1 + `$ErrorActionPreference='Stop'` + native stderr = exception.** `powercfg` prints "does not exist" on stderr; wrap native calls with `Continue` (the run block's `Invoke-Native` does).
- **No Wi-Fi "Power Saving Mode" in this box's power plan** (subgroup `19cad1e3-...` absent). The only Wi-Fi power control is the adapter's "Allow the computer to turn off this device" box, i.e. WMI `root\wmi MSPower_DeviceEnable`; `Set-NetAdapterPowerManagement` on Windows 10 has no parameter for it. It was Enabled until `prepare.ps1` cleared it on 2026-12-06.
- **Qwen4 GGUFs are two files**: `-00001` is the model, `-00002` is the 11.5 GB per-layer n-gram ("engram") table, identical across quants UD-IQ1_S..UD-Q4_K_XL. Both must sit side by side unless `--ple` points elsewhere. Keep the table in RAM with `-ot per_layer_token_embd=CPU`. MTP is inside every quant (the `MTP/` file on HF is not needed).
- **llama-server `--fit` defaults to on** and rewrites unset placement arguments; `start.ps1` passes `--fit off` so `--n-cpu-moe` is what decides the VRAM split.
- **Thinking is on by default** for Qwen4 (`reasoning_effort=high`); for voice, the server starts with `--reasoning off`, otherwise first content waits behind the reasoning stream.
- **VRAM is shared with STT/TTS** (ports 8081/8082 later): don't lower `-NCpuMoe` to fill the card.
