<#
.SYNOPSIS
  Register STT (8081), TTS (8082), the LLM (8080) and LiveKit (7880) as Windows services that start at boot.

.DESCRIPTION
  Runs ON the box (admin), from any directory. Uses WinSW v2.12.0 (pinned, SHA-256 checked),
  downloaded to downloads\winsw\ and copied once per service to bin\winsw\local-llm-<svc>.exe next
  to its generated local-llm-<svc>.xml. Each service runs scripts\service\run.ps1 -Service <svc>,
  which waits for the previous service's /health (load order STT -> TTS -> LLM) and then runs the
  existing start script in the foreground with the manual launch's flags. LiveKit (no GPU, no load
  order) runs bin\livekit\livekit-server.exe; scripts\livekit\install.ps1 provisions it first.
  Every service: Automatic (delayed) start, runs as -Identity (default NT AUTHORITY\LocalService,
  verified to reach the GPU), restarts after 10 s on failure up to 3 times per hour then stays
  stopped, stdout/stderr in logs\service\ (LiveKit: livekit\logs\) rolled at 10 MB, 5 files kept.
  Before registering, the manual instances (start.ps1 -Background) are stopped so no port is held
  twice. Re-running replaces the selected services (-Service, default all) and leaves the others
  running. Rollback: scripts\service\uninstall.ps1.
  Ends with OK / FAILED and exit code (0 ok, 1 prerequisite missing, 2 failed).

.PARAMETER Identity
  Service account: LocalService (default) or LocalSystem.
.PARAMETER Service
  Services to (re)register: any of stt, tts, llm, livekit (default all four).
.PARAMETER NoStart
  Register only; do not start the services now.
.PARAMETER DryRun
  Download nothing, change nothing; print the plan and the generated configuration.
#>
[CmdletBinding()]
param(
  [ValidateSet('LocalService', 'LocalSystem')][string]$Identity = 'LocalService',
  [ValidateSet('stt', 'tts', 'llm', 'livekit')][string[]]$Service = @('stt', 'tts', 'llm', 'livekit'),
  [switch]$NoStart,
  [int]$ReadyTimeoutSec = 900,
  [switch]$DryRun,
  [string]$Root = 'C:\local-llm'
)
Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
$ScriptName = 'service-install'
$WinswUrl = 'https://github.com/winsw/winsw/releases/download/v2.12.0/WinSW-x64.exe'
$WinswSha256 = '05b82d46ad331cc16bdc00de5c6332c1ef818df8ceefcd49c726553209b3a0da'
# Start order = boot load order (run.ps1 enforces it at boot by waiting on /health). LiveKit has no order.
$AllServices = [ordered]@{
  stt = @{ Port = 8081; Health = '/health'; Logs = 'logs\service'; Needs = 'scripts\stt\start.ps1'
    Name = 'local-llm STT (8081)'; Description = 'faster-whisper speech-to-text (WhisperLive ws + /v1/audio/transcriptions), C:\local-llm\stt' }
  tts = @{ Port = 8082; Health = '/health'; Logs = 'logs\service'; Needs = 'scripts\tts\start.ps1'
    Name = 'local-llm TTS (8082)'; Description = 'XTTS-v2 streaming text-to-speech (/v1/audio/speech), C:\local-llm\tts' }
  llm = @{ Port = 8080; Health = '/health'; Logs = 'logs\service'; Needs = 'scripts\serving\start.ps1'
    Name = 'local-llm LLM (8080)'; Description = 'llama-server Qwen4-35B-A3B (OpenAI /v1), C:\local-llm\bin' }
  livekit = @{ Port = 7880; Health = '/'; Logs = 'livekit\logs'; Needs = 'bin\livekit\livekit-server.exe'
    Name = 'local-llm LiveKit (7880)'; Description = 'livekit-server WebRTC SFU (ws 7880, ICE TCP 7881, UDP 50000-50100), C:\local-llm\livekit' }
}
$Services = [ordered]@{}
foreach ($id in $AllServices.Keys) { if ($Service -contains $id) { $Services[$id] = $AllServices[$id] } }

function Get-Winsw {
  $dir = Join-Path $Root 'downloads\winsw'
  $file = Join-Path $dir 'WinSW-x64-v2.12.0.exe'
  if (-not (Test-Path -LiteralPath $file)) {
    if ($DryRun) { Write-Log "DRY RUN: would download $WinswUrl to $file and check SHA-256 $WinswSha256"; return $file }
    New-Item -ItemType Directory -Force -Path $dir | Out-Null
    if ((Invoke-Native 'curl.exe' @('-sSfL', '--retry', '3', '-o', "$file.part", $WinswUrl)) -ne 0) { throw "download failed: $WinswUrl" }
    Move-Item -LiteralPath "$file.part" -Destination $file -Force
  }
  $hash = (Get-FileHash -LiteralPath $file -Algorithm SHA256).Hash.ToLowerInvariant()
  if ($hash -ne $WinswSha256) { throw "WinSW SHA-256 mismatch: $hash (expected $WinswSha256); delete $file and rerun" }
  Write-Log "WinSW v2.12.0 verified: $file"
  return $file
}

function Get-Config([string]$Id, [hashtable]$S) {
  $restart = (1..3 | ForEach-Object { '  <onfailure action="restart" delay="10 sec"/>' }) -join "`r`n"
  @"
<service>
  <id>local-llm-$Id</id>
  <name>$($S.Name)</name>
  <description>$($S.Description). Installed by scripts\service\install.ps1.</description>
  <executable>$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe</executable>
  <arguments>-NoProfile -NonInteractive -ExecutionPolicy Bypass -File "$Root\scripts\service\run.ps1" -Service $Id -Root "$Root"</arguments>
  <workingdirectory>$Root</workingdirectory>
  <startmode>Automatic</startmode>
  <delayedAutoStart/>
$restart
  <onfailure action="none"/>
  <resetfailure>1 hour</resetfailure>
  <stoptimeout>20 sec</stoptimeout>
  <logpath>$Root\$($S.Logs)</logpath>
  <log mode="roll-by-size">
    <sizeThreshold>10240</sizeThreshold>
    <keepFiles>5</keepFiles>
  </log>
</service>
"@
}

function Remove-Existing([string]$Id) {
  $name = "local-llm-$Id"
  $svc = Get-Service -Name $name -ErrorAction SilentlyContinue
  if (-not $svc) { return }
  if ($DryRun) { Write-Log "DRY RUN: would stop and remove existing service $name"; return }
  if ($svc.Status -ne 'Stopped') { Stop-Service -Name $name -Force; Write-Log "stopped $name" }
  if ((Invoke-Native 'sc.exe' @('delete', $name)) -ne 0) { throw "sc delete $name failed" }
}

function Stop-Manual {
  foreach ($area in @('stt', 'tts') | Where-Object { $Services.Contains($_) }) {
    $script = Join-Path $Root "scripts\$area\start.ps1"
    if ($DryRun) { Write-Log "DRY RUN: would run $script -Stop"; continue }
    & $script -Stop -Root $Root | Out-Null
    Write-Log "manual $area instance stopped ($script -Stop)"
  }
  if (-not $Services.Contains('llm')) { return }
  foreach ($p in @(Get-Process llama-server -ErrorAction SilentlyContinue | Where-Object { $_.Path -like "$Root\bin\*" })) {
    if ($DryRun) { Write-Log "DRY RUN: would stop llama-server pid $($p.Id)"; continue }
    Stop-Process -Id $p.Id -Force; Write-Log "manual llama-server pid $($p.Id) stopped"
  }
}

function Wait-AllHealthy {
  $deadline = (Get-Date).AddSeconds($ReadyTimeoutSec)
  foreach ($id in $Services.Keys) {
    $url = "http://127.0.0.1:$($Services[$id].Port)$($Services[$id].Health)"
    $log = "$Root\$($Services[$id].Logs)\local-llm-$id.out.log"
    while ($true) {
      try { if ((Invoke-WebRequest -UseBasicParsing -TimeoutSec 5 $url).StatusCode -eq 200) { Write-Log "$id healthy ($url)"; break } } catch { }
      if ((Get-Date) -ge $deadline) { throw "$id not healthy after $ReadyTimeoutSec s; see $log" }
      if ((Get-Service "local-llm-$id").Status -eq 'Stopped') { throw "local-llm-$id stopped during load; see $log" }
      Start-Sleep -Seconds 5
    }
  }
}

function Invoke-Main {
  Write-Log "Install local-llm services $($Services.Keys -join ', ') as $Identity ($(if ($DryRun) { 'dry run' } else { 'execute' }))"
  foreach ($f in @('scripts\service\run.ps1') + @($Services.Values | ForEach-Object { $_.Needs })) {
    if (Test-Path -LiteralPath (Join-Path $Root $f)) { continue }
    if ($DryRun) { Write-Log "DRY RUN: $Root\$f is missing (a real run stops here)"; continue }
    Complete-Run 1 "missing $Root\$f (copy scripts\ from the repo first; LiveKit: scripts\livekit\install.ps1)"
  }
  $winsw = Get-Winsw
  $bin = Join-Path $Root 'bin\winsw'
  foreach ($id in $Services.Keys) { Remove-Existing $id }
  Stop-Manual
  if (-not $DryRun) { New-Item -ItemType Directory -Force -Path (@($bin) + @($Services.Values | ForEach-Object { Join-Path $Root $_.Logs })) | Out-Null }
  foreach ($id in $Services.Keys) {
    $name = "local-llm-$id"
    $xml = Get-Config $id $Services[$id]
    if ($DryRun) { Write-Log "DRY RUN: would write $bin\$name.xml:`n$xml"; Write-Log "DRY RUN: would register $name as $Identity"; continue }
    Copy-Item -LiteralPath $winsw -Destination (Join-Path $bin "$name.exe") -Force
    Set-Content -LiteralPath (Join-Path $bin "$name.xml") -Value $xml -Encoding UTF8
    if ((Invoke-Native (Join-Path $bin "$name.exe") @('install')) -ne 0) { throw "WinSW install $name failed" }
    if ($Identity -eq 'LocalService') {
      if ((Invoke-Native 'sc.exe' @('config', $name, 'obj=', 'NT AUTHORITY\LocalService')) -ne 0) { throw "sc config $name obj= LocalService failed" }
    }
    Write-Log "registered $name (delayed automatic, $Identity)"
  }
  if ($NoStart -or $DryRun) { Write-Log "services not started now$(if ($NoStart) { ' (-NoStart)' }); they start at boot"; return }
  foreach ($id in $Services.Keys) { Start-Service -Name "local-llm-$id"; Write-Log "started local-llm-$id" }
  Wait-AllHealthy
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
function Invoke-Native([string]$Exe, [string[]]$ArgList) {
  Write-Log "> $Exe $($ArgList -join ' ')"
  $prev = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
  try { & $Exe @ArgList 2>&1 | ForEach-Object { Write-Log "  $_" }; return [int]$LASTEXITCODE } finally { $ErrorActionPreference = $prev }
}
$script:LogFile = $null
Start-LogFile
try { Invoke-Main } catch { Complete-Run 2 $_.Exception.Message }
Complete-Run 0
