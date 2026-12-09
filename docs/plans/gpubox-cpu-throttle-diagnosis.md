Diagnosis by the `diagnosis` agent (Claude, Opus 5.5), 2026-12-09, read-only on gpubox (no fixes, no BIOS/registry/service changes, no reboots).

# gpubox CPU at ~100 C idle, firmware-throttled (2026-12-09): diagnosis

**Owner ask (verbatim):** "i also want the issue on gpubox researched and loggin in place to identify when a future case happens"

## 1. Symptom (as reported; not reproducible now)

- Reported by the lead: CPU ~100 C at idle, `% Processor Performance` ~6%, until the 08:32 AM CT restart on 12-09.
- Now (checked 08:51 AM CT, uptime since 08:40:55): `% Processor Performance` 159-172%, utility 2-6%, 2600 MHz. **Healthy.** The fault cleared with a restart.
- No temperature, fan or pump RPM history exists on the box. Windows has no readable sensor, and CAM logs no telemetry. So the temperature and the onset time come from the lead's live observation, not from any log.

## 2. Key evidence (all times America/Chicago)

| Fact | Evidence |
|---|---|
| **Event 37 is NOT the incident marker.** It fires only for logical CPUs 16-31 (the E-cores), 71 s after every boot and then every 24 h (86400 s). This has happened on almost every day of the log since Jan 2026. | 12-07 boot 00:20:47, then ev37 at 00:22 (71 s), 12-08 00:22 (86401 s) and 12-09 00:22:03 (86400 s). After the 08:33:36 boot: 08:34:50 (71 s). After the 08:40:55 boot: 08:42:09 (71 s). Same pattern in March (13:57 daily). This is the known hybrid-CPU artefact: E-core max is below the advertised nominal, so Windows reports them as "limited by firmware". |
| So "onset 12:22 AM" is an artefact. **The real onset time is unknown.** | 00:22:03 is just the 24 h re-report from the 12-07 boot. |
| A three-process crash cluster at 00:08, 14 min before that, with no heavy load. | 00:08:29 and 00:08:33 SearchApp.exe access violations (ConstraintIndex.Search.dll, chakra.dll); 00:08:37 python.exe torch_cuda.dll 0xc0000409 (TTS); 00:08:50 local-llm-tts.exe (WinSW, .NET) "internal error in the .NET Runtime" plus an access violation. Then TTS start timeout at 00:08:51 (dk-e0f97ccc). |
| A longer instability history | Python access violations in python312.dll on 12-06 02:45, 05:34, 05:37 and 06:22 and on 12-07 00:13; MsMpEng access violation on 12-06; bugchecks 0x3D (2025-12-07), 0x50 (2026-04-27) and 0x139 (2026-07-09). These are random codes in unrelated modules. |
| Two hard resets on 12-06 | Kernel-Power 41 at 01:33:46 and 01:43:53 with BugcheckCode=0, i.e. sudden power loss or reset with no bugcheck. |
| A BERT "fatal hardware error" on every boot since then | WHEA-Logger 1 at every boot from 12-06 01:43 onward (6 boots), and once on 2026-03-24. CPER severity fatal, notify type BOOT. There are 3 sections of type Firmware Error Record Reference (81212a96-...), record GUID 8f87f311-c998-4d9e-a0c4-6065518c4f6d, which is very likely the Intel CrashLog payload. Contents differ slightly per boot. No corrected-error (WHEA 19/47) events exist. |
| Old firmware and microcode | BIOS AMI 5.02 dated 2023-06-11 on an NZXT N7 Z790. CPU microcode revision **0x115** (registry `Update Revision`; the previous revision is also 0x115). |
| Power plan holds the CPU at full clock at idle | "High performance" plan: min processor state AC 100%, max 100%, boost mode 2 (aggressive), EPP policy 0 (max performance), cooling policy active. |
| CAM owns the fan and pump headers | CAM 4.76.9 drives the N7 Z790 Super I/O through CamDriverMb: CPU fan (4-pin), **AIO header (3-pin, DC)** and SYS1-5. Every channel uses the "Silent" curve keyed to CPU temperature. CAM starts only at user logon: it was **not** running from the 12-07 00:20 reboot until the 12-08 07:00 logon, so headers ran on BIOS defaults then. It ran from 12-08 07:01 through the incident. |
| ~~CAM failed during the incident window~~ (retracted) | 12-09 08:25:57: `cam_helper` exit code 4294967295 was NOT a crash: Skippy force-stopped CAM/cam_helper to restart CAM (owner-session action, 2026-12-09). It is not evidence. After the 08:40 reboot CAM and both cam_helper processes are running (started 08:41:39) and CAMService/camsvc are Running. |
| No NZXT Kraken USB device | The only NZXT USB device is VID_1E71&PID_201D (probably the board's own controller). CAM shows no Kraken device. The pump is probably on the board's AIO header (3-pin) or on SATA power; this needs a physical check. |
| Nothing scheduled ran at onset | No scheduled-task events from 23:30 to 01:30. No sleep or wake events. The only Windows Update activity was Defender definitions at 00:31 and 00:34. Wi-Fi driver warnings 21:13-21:22 on 12-08 only. |
| local-llm-gpu-clock | `nvidia-smi -lgc 1500,3165` raises the GPU idle floor (~25 W to ~50 W). It does not touch the CPU or its power limits. |

## 3. Ranked candidate causes

### 1. Cooling stopped working while idle (AIO pump stalled or under-driven, or the pump fan header frozen at a low duty). Confidence: medium.
- **For:** 100 C while *idle* and clamped to ~6% performance means almost no heat was leaving the CPU. A working AIO cannot let an idle 13900K reach TjMax even at full idle clocks. The fault cleared on restart, and BIOS POST resets every header to its default duty. That fits a *drive or control* fault: a 3-pin DC pump on a "Silent" curve that stalled at low voltage, or a header CAM left at a low duty. It fits a mechanically dead pump or paste failure less well, because those would not recover on a restart. (An earlier draft cited a CAM helper crash at 08:25:57 as evidence; that was a manual force-stop, so it is retracted and cause 1 is weaker than first stated: CAM's control path is not shown to be flaky.)
- **Against:** No pump RPM or temperature history exists, and CAM logged no cooling error overnight. The night of 12-07/12-08 ran with no CAM at all and had no reported incident (the absence of an incident there is weak evidence that BIOS control alone is fine).
- **Owner, physical:** open the case and identify the cooler (model, and whether the pump is on the AIO header, CPU_FAN or SATA). In BIOS, set the pump header to full speed / PWM 100% (pumps should not run a "Silent" curve). In CAM, set the AIO/pump channel to Fixed 100% (or "Performance") rather than Silent. Check that the pump is audible and the tubes are warm and cold respectively under load. If the AIO is over ~4-5 years old or shows a stalled-pump RPM, replace it.

### 2. Raptor Lake instability on microcode 0x115 (Vmin shift / elevated idle voltage), possibly with degradation already present. Confidence: high that it is present; low-to-medium that it caused the heat.
- **For:** The box is on 0x115 with a June 2023 BIOS, predating every Intel fix: 0x125 (eTVB), 0x129 (idle/light-load voltage requests), 0x12B (consolidates both; Intel's root-cause fix, Sept 2024) and 0x12F (supplement to 0x12B, 2025). NZXT lists N7 Z790 BIOS 14.03 (0x12B) and **19.02 (microcode 0x133, 2026-07-28)**. The crash pattern is textbook: access violations in unrelated modules (SearchApp, python312, torch_cuda, .NET runtime internal error, MsMpEng), mixed bugcheck codes, and two hard resets on 12-06. The 0x129 bug is specifically *elevated voltage at idle/light load*, which adds idle heat. Combined with the min-state 100% power plan, idle power and heat are higher than they should be.
- **Against:** Elevated idle voltage alone does not push a working AIO to 100 C. It is a contributor and a separate serious problem (degradation is permanent), not a full explanation of the thermal event.
- **Owner, physical:** flash N7 Z790 BIOS **19.02** (microcode 0x133) from NZXT's download page and check its SHA256. Load Intel Default / "Intel Baseline" power settings (PL1/PL2 253 W, ICCMax 307 A, CEP on). If crashes continue after the update, the chip may already be degraded: Intel's extended warranty covers 13th/14th-gen K parts.
- Note: the 00:08 crash cluster may be either a *trigger* (instability) or a *symptom* (an already-hot CPU losing Vmin margin). The onset time decides which, and nothing recorded it.

### 3. PROCHOT or VRM-driven throttle with a misleading temperature reading. Confidence: low.
- **For:** A clamp to ~6% (near minimum ratio) while idle looks like a hard PROCHOT assert (BD-PROCHOT or VR-hot) more than ordinary thermal-velocity throttling, which would settle at whatever clock holds 100 C. The 12-06 hard resets plus the persistent CrashLog BERT record are consistent with a power-delivery or catastrophic event.
- **Against:** The lead saw ~100 C. Nothing shows VRM temperature, and no WHEA corrected errors appear.
- **Owner:** in BIOS, note the VRM/MOS temperature and the board's PROCHOT settings. Read the CrashLog with the BIOS update in place; a newer BIOS may clear or decode it.

### 4. Thermal paste or mount degradation. Confidence: low.
- **Against:** It would show at every load and would not be cured by a restart. This morning's post-restart idle was healthy (perf 160-170%).
- **Owner:** repaste and remount only if candidate 1 checks out clean and the event recurs. A contact-frame/ILM washer issue is common on LGA1700.

### 5. Runaway process, Windows Update, GPU clock lock or a scheduled job. Confidence: very low.
- **Against:** The reported load was low. No task, Windows Update reboot or sleep transition occurred near the window. The GPU lock adds ~25 W of GPU heat to the case, not CPU heat. The current top CPU consumer is cam_helper (67 s of CPU time in 10 min); that is notable but small.

## 4. Unknowns

- The real onset time, the CPU temperature curve, and whether the pump or fans were spinning. None of this was logged.
- The cooler model and where the pump draws its power.
- Whether the 00:08 crash cluster came before or after the heat.
- The CrashLog contents (needs Intel tooling or a BIOS that decodes it).
- Where the "100 C" figure came from (CAM UI presumably) and whether that sensor path is trustworthy.

## 5. Logging needed to tell the causes apart next time

The current watch (`scripts/health/cpu-watch.ps1` + `cpu-collect.ps1`, every 5 min from devpc) has three gaps.

1. **Drop event 37 as a trigger** (or count only events that are *not* the boot+71 s / 24 h E-core report). As built, it fires after every boot and every day at the same minute. `% Processor Performance` < 30% at idle, sustained, is the right throttle signal, so keep it.
2. **It has no temperature or pump/fan RPM.** These are what separate cause 1 (pump RPM near 0 or low, temperature high), cause 2 (temperature normal, crashes, high idle VID) and cause 3 (PROCHOT with normal temperature). Options, all owner-approved installs:
   - **HWiNFO64** in sensors-only mode with CSV logging (every 10-30 s, rotated) of: CPU package temperature, core max temperature, the PROCHOT/thermal-throttling flags ("Core Thermal Throttling", "Package/Ring Thermal Throttling", "IA: PROCHOT"), Vcore/VID, package power, the CPU fan / AIO pump / SYS fan RPMs from the Super I/O, and VRM temperature. cpu-collect reads the last CSV line. This is the most complete single source.
   - Or LibreHardwareMonitor running as a service with its web/JSON endpoint. It is less complete on N7 Z790 Super I/O, and its driver is flagged by some AV products.
3. **Add context per alert:** CAM process state (`cam_helper` up and its start time), an uptime and boot marker, the last Application Error 1000/1023 and WHEA event, and the top 5 processes by CPU delta. All are readable without a driver; this lets an alert say "pump 0 RPM, CAM helper crashed at X" or "temperature normal, PROCHOT set".
4. Keep the Application-log crash count per hour as a separate instability signal. Two or more unrelated processes crashing within 60 s is the Vmin-shift fingerprint.

## 6. Recommended order for the owner

1. Physically identify the cooler and pump power. Set the pump to a fixed 100% in BIOS and CAM (cheap, reversible, and addresses cause 1).
2. Flash BIOS 19.02 (microcode 0x133) with Intel default power limits (addresses cause 2; it is needed regardless). Services come back by themselves after the restart.
3. Approve installing HWiNFO CSV logging, and fix the event 37 rule in cpu-watch (developer-light).
4. Optional: set the min processor state to 5-10% (not 100%) to cut idle heat; check this first against the TTS latency work (README "TTS first audio after idle").

## Commands run (all read-only)

Over `ssh user@192.0.2.10` running scratch scripts in `C:\local-llm\diag\` (removed afterwards): Win32_BIOS / Win32_BaseBoard / Win32_Processor; the `CentralProcessor\0` registry key; Get-WinEvent on System (Kernel-Processor-Power 37/55, WHEA-Logger 1, Kernel-Power 41/109, boots 12/13, 1074, SCM 7031/7000/7009/7036), Application (1000/1023), TaskScheduler/Operational; WHEA raw CPER decoded locally with node; `powercfg /q` and `/qh` for SUB_PROCESSOR; Get-Counter (performance, utility, frequency); Get-Process; Get-PnpDevice for VID_1E71; NZXT CAM config (`coolingController.json`) and logs (`cam.log`, `cam_helper.log`, `renderer.log`, copied to devpc `.tmp/diag/cam/`). Web: [Intel 0x12F post](https://community.intel.com/t5/Mobile-and-Desktop-Processors/Intel-Core-13th-and-14th-Gen-Vmin-Shift-Instabilty-Update-New/m-p/1686948), [Intel root cause / 0x12B](https://community.intel.com/t5/Processors/Intel-Core-13th-and-14th-Gen-Desktop-Instability-Root-Cause/m-p/1635088), [Tom's Hardware 0x12F](https://www.tomshardware.com/pc-components/cpus/raptor-lake-instability-saga-continues-as-intel-releases-0x12f-update-to-fix-vmin-instability), [NZXT N7 Z790 downloads](https://support.nzxt.com/hc/en-us/articles/35876451878043-N7-Z790-Downloads) (the 19.02 = 0x133 entry was read from a search snippet, not the page itself; confirm on the page before flashing).
