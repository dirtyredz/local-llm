<#
.SYNOPSIS
  Service entry point (WinSW runs this): start one of the three model services in the foreground.

.DESCRIPTION
  Runs ON the box under the Windows service created by scripts\service\install.ps1. For -Service
  stt | tts | llm it:
    1. trims that service's per-launch logs to the newest -KeepLogs files;
    2. waits (up to -WaitSec, then starts anyway) for the previous service's /health so models load
       one after another at boot: STT (8081), then TTS (8082), then the LLM (8080);
    3. stops a stale instance of the same server (a manual -Background run, or an orphan left by a
       crash) so the port is free;
    4. runs the existing start script in foreground mode with the same flags the manual
       -Background launch used, and exits with its exit code (non-zero -> WinSW restart policy).
  Output goes to stdout, which WinSW writes to C:\local-llm\logs\service\ (rolled by size).
  Exit codes: 0 server ended normally, 1 prerequisite missing, 2 failed.

.PARAMETER DryRun
  Print what would be waited for, stopped and launched; change nothing.
#>
[CmdletBinding()]
param(
  [Parameter(Mandatory)][ValidateSet('stt', 'tts', 'llm')][string]$Service,
  [int]$WaitSec = 600,
  [int]$KeepLogs = 10,
  [switch]$DryRun,
  [string]$Root = 'C:\local-llm'
)
Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
$ScriptName = "service-run-$Service"

$Services = @{
  stt = @{ Script = 'scripts\stt\start.ps1'; After = $null; Logs = @('stt\logs\stt-start-*.log')
    Args = @{ Model = 'large-v3-turbo'; Port = 8081; ListenAddress = '0.0.0.0'; SameOutputThreshold = 3 } }
  tts = @{ Script = 'scripts\tts\start.ps1'; After = 8081; Logs = @('tts\logs\tts-start-*.log')
    Args = @{ Engine = 'xtts'; Port = 8082; ListenAddress = '0.0.0.0'; KeepWarmS = 5; KeepWarmFull = $true } }
  llm = @{ Script = 'scripts\serving\start.ps1'; After = 8082; Logs = @('logs\llama-server-*.log', 'logs\serving-start-*.log')
    Args = @{ Quant = 'UD-IQ4_NL'; NCpuMoe = 30; Context = 8192; Port = 8080; ListenAddress = '0.0.0.0'; ModelAlias = 'qwen4-35b-a3b' } }
}

function Remove-OldLogs([string[]]$Patterns) {
  foreach ($pattern in $Patterns) {
    $old = @(Get-ChildItem -Path (Join-Path $Root $pattern) -File -ErrorAction SilentlyContinue | Sort-Object Name -Descending | Select-Object -Skip $KeepLogs)
    if (-not $old) { continue }
    if ($DryRun) { Write-Log "DRY RUN: would delete $($old.Count) old log(s) matching $pattern"; continue }
    $old | Remove-Item -Force -ErrorAction SilentlyContinue
    Write-Log "deleted $($old.Count) old log(s) matching $pattern"
  }
}

function Wait-Health([int]$Port) {
  $url = "http://127.0.0.1:$Port/health"
  if ($DryRun) { Write-Log "DRY RUN: would wait up to $WaitSec s for $url"; return }
  Write-Log "waiting up to $WaitSec s for $url (load order STT -> TTS -> LLM)"
  $deadline = (Get-Date).AddSeconds($WaitSec)
  while ((Get-Date) -lt $deadline) {
    try { if ((Invoke-WebRequest -UseBasicParsing -TimeoutSec 5 $url).StatusCode -eq 200) { Write-Log "$url is up"; return } } catch { }
    Start-Sleep -Seconds 5
  }
  Write-Log "$url not up after $WaitSec s; starting anyway"
}

function Stop-Stale([string]$StartScript) {
  if ($Service -ne 'llm') {
    if ($DryRun) { Write-Log "DRY RUN: would run $StartScript -Stop"; return }
    & $StartScript -Stop -Root $Root | Out-Null
    return
  }
  $bin = Join-Path $Root 'bin'
  foreach ($p in @(Get-Process llama-server -ErrorAction SilentlyContinue | Where-Object { $_.Path -like "$bin\*" })) {
    if ($DryRun) { Write-Log "DRY RUN: would stop stale llama-server pid $($p.Id)"; continue }
    Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue
    Write-Log "stopped stale llama-server pid $($p.Id)"
  }
}

function Invoke-Main {
  $s = $Services[$Service]
  $startScript = Join-Path $Root $s.Script
  if (-not (Test-Path -LiteralPath $startScript)) { Complete-Run 1 "missing $startScript" }
  Write-Log "service $Service as $([Security.Principal.WindowsIdentity]::GetCurrent().Name) ($(if ($DryRun) { 'dry run' } else { 'run' }))"
  Remove-OldLogs $s.Logs
  if ($s.After) { Wait-Health $s.After }
  Stop-Stale $startScript
  $flags = $s.Args
  if ($DryRun) { Write-Log "DRY RUN: would run $startScript $(($flags.GetEnumerator() | ForEach-Object { "-$($_.Key) $($_.Value)" }) -join ' ') -Root $Root"; return }
  & $startScript @flags -Root $Root
  $code = [int]$LASTEXITCODE
  if ($code -ne 0) { Complete-Run 2 "$($s.Script) exited with $code" }
}

# ---- run block (inline by design: every scripts/<area>/<verb>.ps1 carries the same ~20 lines) ----
# No log file of its own: stdout is captured by WinSW under logs\service\.
function Write-Log([string]$Message) {
  Write-Host ('{0} {1}' -f (Get-Date -Format 'HH:mm:ss'), $Message)
}
function Complete-Run([int]$Code, [string]$Reason) {
  if ($Reason) { Write-Log "STOPPED: $Reason" }
  Write-Log $(if ($Code -eq 0) { 'OK' } else { "FAILED (exit $Code)" })
  exit $Code
}
try { Invoke-Main } catch { Complete-Run 2 $_.Exception.Message }
Complete-Run 0
