<#
.SYNOPSIS
  Health check for the model services (LLM 8080, STT 8081, TTS 8082) LiveKit (7880) and the voice-service (4390), from devpc or the box.

.DESCRIPTION
  Runs from any directory, on devpc or on the box. For each service: GET /health must be 200,
  then one bounded real request:
    LLM: a short non-streamed chat completion must return content;
    STT: POST /v1/audio/transcriptions with -SttWav (16 kHz mono WAV) must return text; without a
         WAV (default: the newest *.16k.wav under the repo's .tmp\) the STT request is skipped with a note;
    TTS: one short /v1/audio/speech synthesis must return PCM bytes;
    LiveKit: GET http://<host>:7880/ must return 200 'OK' (livekit-server's own health answer);
    voice-service: GET :4390/health must return 200 {"status":"ok",...}. SKIPPED (not a failure) while the
         service is not deployed: with -Local when local-llm-voice is not Running, remotely when nothing answers.
  -Local (on the box only) adds: service state/start mode/account, GPU memory (total and per
  process), power settings (AC sleep/hibernate/hybrid sleep = 0, hibernation unavailable, Wi-Fi
  adapter not allowed to power off), the five services (voice: SKIPPED while Stopped/Manual), and that each server process's executable and working
  directory are under -Root.
  Changes nothing. Ends with OK / FAILED and exit code (0 all passed, 2 a check failed).

.PARAMETER HostName
  Box address (default 192.0.2.10; on the box 127.0.0.1 also works).
.PARAMETER DryRun
  List the checks without sending any request.
#>
[CmdletBinding()]
param(
  [string]$HostName = '192.0.2.10',
  [string]$SttWav,
  [switch]$Local,
  [int]$TimeoutSec = 60,
  [switch]$DryRun,
  [string]$Root = 'C:\local-llm'
)
Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
$ScriptName = 'health-check'
$script:Failures = 0

function Test-Step([string]$Name, [scriptblock]$Body) {
  if ($DryRun) { Write-Log "DRY RUN: would check $Name"; return }
  $t = [Diagnostics.Stopwatch]::StartNew()
  try { $detail = & $Body; Write-Log ("PASS {0} ({1} ms) {2}" -f $Name, $t.ElapsedMilliseconds, $detail) }
  catch { $script:Failures++; Write-Log ("FAIL {0} ({1} ms) {2}" -f $Name, $t.ElapsedMilliseconds, $_.Exception.Message) }
}

function Invoke-Json([string]$Url, $Body) {
  $json = $Body | ConvertTo-Json -Depth 5 -Compress
  Invoke-RestMethod -Method Post -Uri $Url -ContentType 'application/json' -Body ([Text.Encoding]::UTF8.GetBytes($json)) -TimeoutSec $TimeoutSec
}

function Test-Remote {
  foreach ($port in 8080, 8081, 8082) {
    Test-Step "health :$port" { $r = Invoke-WebRequest -UseBasicParsing -TimeoutSec 10 "http://$HostName`:$port/health"; "HTTP $($r.StatusCode) $($r.Content)" }
  }
  Test-Step 'LLM completion :8080' {
    $r = Invoke-Json "http://$HostName`:8080/v1/chat/completions" @{ model = 'qwen4-35b-a3b'; max_tokens = 12; stream = $false
      messages = @(@{ role = 'user'; content = 'Reply with exactly: health check ok' }) }
    $text = "$($r.choices[0].message.content)".Trim()
    if (-not $text) { throw 'empty completion' }
    "content '$text'"
  }
  $wav = $SttWav
  if (-not $wav) {
    $tmp = Join-Path (Split-Path -Parent (Split-Path -Parent $PSScriptRoot)) '.tmp'
    $wav = Get-ChildItem -Path $tmp -Filter '*.16k.wav' -Recurse -File -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending | Select-Object -First 1 -ExpandProperty FullName
  }
  if (-not $wav -or -not (Test-Path -LiteralPath $wav)) { Write-Log 'SKIP STT transcription :8081 (no 16 kHz WAV: pass -SttWav <file>)' }
  else {
    Test-Step 'STT transcription :8081' {
      $prev = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
      $out = & curl.exe -sS --max-time $TimeoutSec -F "file=@$wav" -F 'model=whisper-1' "http://$HostName`:8081/v1/audio/transcriptions" 2>&1
      $code = $LASTEXITCODE; $ErrorActionPreference = $prev
      if ($code -ne 0) { throw "curl exit $code $out" }
      $text = "$((($out -join '') | ConvertFrom-Json).text)".Trim()
      if (-not $text) { throw "no text in $out" }
      "$(Split-Path -Leaf $wav) -> '$text'"
    }
  }
  Test-Step 'LiveKit :7880' {
    $r = Invoke-WebRequest -UseBasicParsing -TimeoutSec 10 "http://$HostName`:7880/"
    if ("$($r.Content)".Trim() -ne 'OK') { throw "HTTP $($r.StatusCode) body '$($r.Content)'" }
    "HTTP $($r.StatusCode) $($r.Content)"
  }
  Test-Voice
  Test-Step 'TTS synthesis :8082' {
    $voice = @((Invoke-RestMethod -TimeoutSec 10 "http://$HostName`:8082/health").voices)[0]
    $json = @{ model = 'tts'; input = 'Health check.'; voice = $voice; response_format = 'pcm' } | ConvertTo-Json -Compress
    $r = Invoke-WebRequest -UseBasicParsing -Method Post -Uri "http://$HostName`:8082/v1/audio/speech" -ContentType 'application/json' -Body $json -TimeoutSec $TimeoutSec
    $bytes = $r.RawContentLength
    if ($bytes -le 0) { throw 'no audio bytes' }
    "voice $voice, $bytes bytes PCM at $($r.Headers['X-Sample-Rate']) Hz"
  }
}

function Get-VoiceState {
  if (-not $Local) { return $null }
  $s = Get-CimInstance Win32_Service -Filter "Name='local-llm-voice'"
  if (-not $s) { return 'not installed' }
  return $s.State
}

function Test-Voice {
  $state = Get-VoiceState
  if ($state -and $state -ne 'Running') { Write-Log "SKIP voice-service :4390 (local-llm-voice $state; not deployed yet)"; return }
  if ($DryRun) { Write-Log 'DRY RUN: would check voice /health :4390'; return }
  $t = [Diagnostics.Stopwatch]::StartNew()
  try { $r = Invoke-WebRequest -UseBasicParsing -TimeoutSec 10 "http://$HostName`:4390/health" }
  catch {
    if (-not $state -and -not $_.Exception.Response) { Write-Log "SKIP voice-service :4390 (nothing answers: $($_.Exception.Message); not deployed, or run with -Local on the box)"; return }
    $script:Failures++; Write-Log ("FAIL voice health :4390 ({0} ms) {1}" -f $t.ElapsedMilliseconds, $_.Exception.Message); return
  }
  $status = try { ($r.Content | ConvertFrom-Json).status } catch { $null }
  if ($r.StatusCode -eq 200 -and $status -eq 'ok') { Write-Log ("PASS voice health :4390 ({0} ms) HTTP 200 {1}" -f $t.ElapsedMilliseconds, $r.Content) }
  else { $script:Failures++; Write-Log "FAIL voice health :4390 HTTP $($r.StatusCode) body '$($r.Content)'" }
}

function Get-Cwd([int]$ProcessId) {
  if (-not ('ProcCwd' -as [type])) {
    Add-Type -TypeDefinition @'
using System; using System.Runtime.InteropServices; using System.Text;
public static class ProcCwd {
  [DllImport("ntdll.dll")] static extern int NtQueryInformationProcess(IntPtr h, int c, IntPtr[] info, int len, IntPtr ret);
  [DllImport("kernel32.dll")] static extern IntPtr OpenProcess(int access, bool inherit, int pid);
  [DllImport("kernel32.dll")] static extern bool ReadProcessMemory(IntPtr h, IntPtr addr, byte[] buf, IntPtr size, IntPtr read);
  [DllImport("kernel32.dll")] static extern bool CloseHandle(IntPtr h);
  static byte[] Read(IntPtr h, IntPtr addr, int n) { var b = new byte[n]; if (!ReadProcessMemory(h, addr, b, (IntPtr)n, IntPtr.Zero)) throw new Exception("ReadProcessMemory failed"); return b; }
  // x64 only: PEB+0x20 = ProcessParameters; RTL_USER_PROCESS_PARAMETERS+0x38 = CurrentDirectory.DosPath.
  public static string Get(int pid) {
    IntPtr h = OpenProcess(0x0410, false, pid);
    if (h == IntPtr.Zero) throw new Exception("OpenProcess failed");
    try {
      var pbi = new IntPtr[6];
      if (NtQueryInformationProcess(h, 0, pbi, IntPtr.Size * 6, IntPtr.Zero) != 0) throw new Exception("NtQueryInformationProcess failed");
      IntPtr pp = (IntPtr)BitConverter.ToInt64(Read(h, IntPtr.Add(pbi[1], 0x20), 8), 0);
      byte[] us = Read(h, IntPtr.Add(pp, 0x38), 16);
      int len = BitConverter.ToUInt16(us, 0);
      return Encoding.Unicode.GetString(Read(h, (IntPtr)BitConverter.ToInt64(us, 8), len));
    } finally { CloseHandle(h); }
  }
}
'@
  }
  [ProcCwd]::Get($ProcessId)
}

function Get-AcIndex([string]$Setting) {
  $prev = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
  $text = (& powercfg.exe /q SCHEME_CURRENT SUB_SLEEP $Setting 2>&1) -join "`n"; $ErrorActionPreference = $prev
  if ($text -match 'Current AC Power Setting Index:\s*0x([0-9a-fA-F]+)') { return [Convert]::ToInt32($Matches[1], 16) }
  throw "cannot read $Setting"
}

function Test-Local {
  foreach ($id in 'stt', 'tts', 'llm', 'livekit', 'voice') {
    if ($id -eq 'voice' -and (Get-VoiceState) -ne 'Running') { Write-Log "SKIP service local-llm-voice ($(Get-VoiceState): not deployed yet)"; continue }
    Test-Step "service local-llm-$id" {
      $s = Get-CimInstance Win32_Service -Filter "Name='local-llm-$id'"
      if (-not $s) { throw 'not installed' }
      $delayed = (Get-ItemProperty "HKLM:\SYSTEM\CurrentControlSet\Services\local-llm-$id" -Name DelayedAutostart -ErrorAction SilentlyContinue).DelayedAutostart
      if ($s.State -ne 'Running' -or $s.StartMode -ne 'Auto') { throw "state $($s.State), start $($s.StartMode)" }
      "Running, Auto$(if ($delayed -eq 1) { ' (delayed)' }), as $($s.StartName)"
    }
  }
  Test-Step 'GPU memory' {
    $g = (& nvidia-smi.exe --query-gpu=memory.used,memory.total --format=csv,noheader,nounits) -split ','
    $per = (Get-Counter '\GPU Process Memory(*)\Dedicated Usage' -ErrorAction SilentlyContinue).CounterSamples |
      Where-Object { $_.CookedValue -gt 256MB } | ForEach-Object {
        $procId = [int]($_.InstanceName -replace '^pid_(\d+)_.*$', '$1')
        '{0}({1})={2:N1}GB' -f (Get-Process -Id $procId -ErrorAction SilentlyContinue).ProcessName, $procId, ($_.CookedValue / 1GB) }
    "used $($g[0].Trim()) / $($g[1].Trim()) MiB; $($per -join ' ')"
  }
  Test-Step 'power: no sleep/hibernate' {
    $v = foreach ($s in 'STANDBYIDLE', 'HIBERNATEIDLE', 'HYBRIDSLEEP') { $x = Get-AcIndex $s; if ($x -ne 0) { throw "$s (AC) = $x" }; "$s=0" }
    $prev = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
    $avail = (& powercfg.exe /a 2>&1) -join "`n"; $ErrorActionPreference = $prev
    if ($avail -notmatch 'Hibernation has not been enabled|Hibernation is not available') { throw 'hibernation is available' }
    "$($v -join ' '), hibernation unavailable"
  }
  Test-Step 'power: Wi-Fi adapter may not power off' {
    $out = foreach ($a in (Get-NetAdapter -Physical | Where-Object { $_.NdisPhysicalMedium -eq 9 })) {
      $pe = Get-CimInstance -Namespace root\wmi -ClassName MSPower_DeviceEnable | Where-Object { $_.InstanceName -like "$($a.PnPDeviceID)*" }
      if ($pe -and $pe.Enable) { throw "$($a.Name): 'allow the computer to turn off this device' is on" }
      "$($a.Name) ok"
    }
    "$out"
  }
  Test-Step "process paths under $Root" {
    $procs = @(Get-CimInstance Win32_Process | Where-Object { $_.Name -eq 'llama-server.exe' -or ($_.Name -eq 'python.exe' -and $_.CommandLine -like "*$Root\scripts\*") })
    if ($procs.Count -eq 0) { throw 'no server processes found' }
    $bad = @(); $seen = @()
    foreach ($p in $procs) {
      $cwd = Get-Cwd $p.ProcessId
      $seen += "$($p.Name)($($p.ProcessId)) cwd=$cwd"
      if ($p.ExecutablePath -notlike "$Root\*" -or $cwd -notlike "$Root\*") { $bad += "$($p.Name)($($p.ProcessId)) exe=$($p.ExecutablePath) cwd=$cwd" }
    }
    if ($bad) { throw "outside root: $($bad -join '; ')" }
    $seen -join '; '
  }
}

function Invoke-Main {
  Write-Log "Health check $HostName$(if ($Local) { ' + local' }) ($(if ($DryRun) { 'dry run' } else { 'execute' }))"
  Test-Remote
  if ($Local) { Test-Local }
  if ($script:Failures) { Complete-Run 2 "$script:Failures check(s) failed" }
}

# ---- run block (inline by design: every scripts/<area>/<verb>.ps1 carries the same ~20 lines) ----
function Write-Log([string]$Message) {
  $line = '{0} {1}' -f (Get-Date -Format 'HH:mm:ss'), $Message
  Write-Host $line
  if ($script:LogFile) { Add-Content -LiteralPath $script:LogFile -Value $line -Encoding UTF8 }
}
function Start-LogFile {
  $dir = Join-Path $Root 'logs'
  if (Test-Path -LiteralPath $dir) { $script:LogFile = Join-Path $dir ('{0}-{1}.log' -f $ScriptName, (Get-Date -Format 'yyyyMMdd-HHmmss')) }
}
function Complete-Run([int]$Code, [string]$Reason) {
  if ($Reason) { Write-Log "STOPPED: $Reason" }
  $final = if ($Code -eq 0) { 'OK' } else { "FAILED (exit $Code)" }
  Write-Log ($final + $(if ($script:LogFile) { " log: $script:LogFile" } else { '' }))
  exit $Code
}
$script:LogFile = $null
Start-LogFile
try { Invoke-Main } catch { Complete-Run 2 $_.Exception.Message }
Complete-Run 0
